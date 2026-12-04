const std = @import("std");

const Build = std.Build;
const LazyPath = Build.LazyPath;

const CORELIBS_BASE = "https://github.com/otherfault/SkenaCoreLibs/releases/download/latest/";
const DEFAULT_ANDROID_API: u32 = 28; // Zig 0.17 std memakai preadv64/pwritev64 (API >= 24).

const Platform = enum {
    linux_x64,
    android_arm64,
    windows_x64,
};

const CoreLibs = struct {
    root: LazyPath,
    include: LazyPath,
    lib: LazyPath,

    fn sub(self: CoreLibs, b: *Build, name: []const u8) LazyPath {
        return self.root.path(b, name);
    }
};

fn expandHome(b: *Build, path: []const u8) []const u8 {
    if (path.len > 0 and path[0] == '~') {
        const home = envOption(b, "HOME") orelse return path;
        return std.fs.path.join(b.allocator, &.{ home, path[1..] }) catch path;
    }
    return path;
}

fn envOption(b: *Build, name: []const u8) ?[]const u8 {
    return b.graph.environ_map.get(name);
}

fn lazyAbs(b: *Build, path: []const u8) LazyPath {
    return b.graph.cwdRelativePath(path);
}

fn writeLibCConfig(
    b: *Build,
    name: []const u8,
    include_dir: []const u8,
    sys_include_dir: []const u8,
    crt_dir: []const u8,
    msvc_lib_dir: []const u8,
    kernel32_lib_dir: []const u8,
    cc_dir: []const u8,
) LazyPath {
    const contents = std.fmt.allocPrint(b.allocator,
        \\include_dir={s}
        \\sys_include_dir={s}
        \\crt_dir={s}
        \\msvc_lib_dir={s}
        \\kernel32_lib_dir={s}
        \\cc_dir={s}
        \\darwin_sdk_dir=
        \\
    , .{ include_dir, sys_include_dir, crt_dir, msvc_lib_dir, kernel32_lib_dir, cc_dir }) catch @panic("OOM");
    const files = b.addWriteFiles();
    return files.add(name, contents);
}

/// Paket prebuilt bisa diberikan lewat -Dcorelibs=<dir>. Kalau tidak, build
/// memakai corelibs/<platform> hasil `bun run sdk`. Jika belum ada, bundle
/// diunduh dari release SkenaCoreLibs "latest" ke cache build.
fn defaultCoreLibsDir(platform: Platform) []const u8 {
    return switch (platform) {
        .linux_x64 => "corelibs/linux",
        .android_arm64 => "corelibs/android",
        .windows_x64 => "corelibs/windows",
    };
}

fn hasExtractedCoreLibs(b: *Build, root: []const u8) bool {
    const include = std.fs.path.join(b.allocator, &.{ root, "include" }) catch return false;
    const lib = std.fs.path.join(b.allocator, &.{ root, "lib" }) catch return false;
    std.Io.Dir.cwd().access(b.graph.io, include, .{}) catch return false;
    std.Io.Dir.cwd().access(b.graph.io, lib, .{}) catch return false;
    return true;
}

fn acquireCoreLibs(b: *Build, platform: Platform) CoreLibs {
    if (b.option([]const u8, "corelibs", "Direktur SDK SkenaCoreLibs yang sudah diekstrak (berisi include/ dan lib/)")) |p| {
        const root = lazyAbs(b, expandHome(b, p));
        return .{ .root = root, .include = root.path(b, "include"), .lib = root.path(b, "lib") };
    }

    const local_root = defaultCoreLibsDir(platform);
    if (hasExtractedCoreLibs(b, local_root)) {
        const root = lazyAbs(b, local_root);
        return .{ .root = root, .include = root.path(b, "include"), .lib = root.path(b, "lib") };
    }

    const asset = switch (platform) {
        .android_arm64 => "skena-sdk-android-arm64.zip",
        .windows_x64 => "skena-sdk-windows-x64.zip",
        .linux_x64 => "skena-sdk-linux-x64-baseline.tar.gz",
    };
    const is_zip = std.mem.endsWith(u8, asset, ".zip");
    const host_is_windows = b.graph.host.result.os.tag == .windows;
    const url = std.fmt.allocPrint(b.allocator, "{s}{s}", .{ CORELIBS_BASE, asset }) catch @panic("OOM");

    const curl = b.addSystemCommand(&.{ "curl", "-fL", "--retry", "3", "--connect-timeout", "15", "-sS" });
    curl.addArg("-o");
    const archive = curl.addOutputFileArg(asset);
    curl.addArg(url);

    if (is_zip and host_is_windows) {
        const extract = b.addSystemCommand(&.{ "powershell", "-NoProfile", "-NonInteractive", "-Command", "Expand-Archive" });
        extract.addArg("-Path");
        extract.addFileArg(archive);
        extract.addArg("-DestinationPath");
        const root = extract.addOutputDirectoryArg2("skena-sdk", .{});
        extract.addArg("-Force");
        return .{ .root = root, .include = root.path(b, "include"), .lib = root.path(b, "lib") };
    }

    const extract = if (is_zip)
        b.addSystemCommand(&.{ "unzip", "-q" })
    else
        b.addSystemCommand(&.{"tar"});

    if (is_zip) {
        extract.addFileArg(archive);
        extract.addArg("-d");
    } else {
        extract.addArg("-xzf");
        extract.addFileArg(archive);
        extract.addArg("-C");
    }
    const root = extract.addOutputDirectoryArg2("skena-sdk", .{});
    return .{ .root = root, .include = root.path(b, "include"), .lib = root.path(b, "lib") };
}

fn addSdkIncludes(b: *Build, step: anytype, sdk: CoreLibs, system_includes: []const LazyPath) void {
    // Header sistem target harus lebih dulu supaya translate-c tidak memakai
    // header glibc host saat cross-compile.
    for (system_includes) |p| step.addIncludePath(p);
    step.addIncludePath(sdk.include);
    step.addIncludePath(sdk.sub(b, "modules"));
    step.addIncludePath(sdk.sub(b, "third_party"));
}

fn ndkHostDir(b: *Build) []const u8 {
    return switch (b.graph.host.result.os.tag) {
        .linux => "linux-x86_64",
        .windows => "windows-x86_64",
        .macos => "darwin-x86_64",
        else => "linux-x86_64",
    };
}

fn findNdkToolchain(b: *Build) ?[]const u8 {
    var sdk_root: ?[]const u8 = b.option([]const u8, "android-sdk", "Android SDK root (default: $ANDROID_SDK_ROOT, $ANDROID_HOME, atau ~/Android/Sdk)");
    if (sdk_root == null) sdk_root = envOption(b, "ANDROID_SDK_ROOT");
    if (sdk_root == null) sdk_root = envOption(b, "ANDROID_HOME");
    if (sdk_root == null) sdk_root = expandHome(b, "~/Android/Sdk");

    const ndk_root = std.fs.path.join(b.allocator, &.{ sdk_root.?, "ndk" }) catch return null;
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, ndk_root, .{ .iterate = true }) catch return null;
    defer dir.close(b.graph.io);

    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (it.next(b.graph.io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        if (entry.name.len == 0 or !std.ascii.isDigit(entry.name[0])) continue;
        if (best == null or std.mem.order(u8, entry.name, best.?) == .gt) {
            best = b.allocator.dupe(u8, entry.name) catch continue;
        }
    }
    if (best == null) return null;

    return std.fs.path.join(b.allocator, &.{ ndk_root, best.?, "toolchains", "llvm", "prebuilt", ndkHostDir(b) }) catch null;
}

const AndroidNdk = struct {
    toolchain: []const u8,
    api: u32,
    clangxx: []const u8,
    sysroot: []const u8,
    lib_api: []const u8,
};

fn requireAndroidNdk(b: *Build, requested_api: u32) ?AndroidNdk {
    const toolchain = findNdkToolchain(b) orelse {
        const fail = b.addFail("Android NDK tidak ditemukan. Pasang NDK di ~/Android/Sdk atau berikan -Dandroid-sdk=<path>.");
        b.getInstallStep().dependOn(&fail.step);
        return null;
    };

    const api = requested_api;
    const suffix = if (b.graph.host.result.os.tag == .windows) ".cmd" else "";
    const compiler_name = std.fmt.allocPrint(b.allocator, "aarch64-linux-android{d}-clang++{s}", .{ api, suffix }) catch @panic("OOM");
    const sysroot = std.fs.path.join(b.allocator, &.{ toolchain, "sysroot" }) catch @panic("OOM");
    const lib_api = std.fs.path.join(b.allocator, &.{ sysroot, "usr", "lib", "aarch64-linux-android" }) catch @panic("OOM");
    const lib_level = std.fmt.allocPrint(b.allocator, "{s}{c}{d}", .{ lib_api, std.fs.path.sep, api }) catch @panic("OOM");

    return .{
        .toolchain = toolchain,
        .api = api,
        .clangxx = std.fs.path.join(b.allocator, &.{ toolchain, "bin", compiler_name }) catch @panic("OOM"),
        .sysroot = sysroot,
        .lib_api = lib_level,
    };
}

const WindowsSdk = struct {
    root: []const u8,
    version: []const u8,
    include_ucrt: []const u8,
    include_um: []const u8,
    include_shared: []const u8,
    lib_ucrt: []const u8,
    lib_um: []const u8,
    // MSVC CRT/STL (vcruntime.h, libcmt.lib, ...). Bukan bagian dari Windows
    // SDK; di Linux biasanya berasal dari xwin atau salinan Visual Studio.
    include_crt: ?[]const u8 = null,
    lib_crt: ?[]const u8 = null,
};

fn dirExists(b: *Build, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, path, .{}) catch return false;
    dir.close(b.graph.io);
    return true;
}

/// xwin memakai nama arsitektur LLVM (`x86_64`), Visual Studio memakai `x64`.
fn findMsvcLibDir(b: *Build, root: []const u8) ?[]const u8 {
    for ([_][]const u8{ "x64", "x86_64" }) |arch| {
        const path = std.fs.path.join(b.allocator, &.{ root, "lib", arch }) catch return null;
        if (dirExists(b, path)) return path;
    }
    return null;
}

/// SDK library root bisa `Lib/<versi>/{ucrt,um}/x64` atau `.../x86_64`.
fn findSdkArchDir(b: *Build, root: []const u8, component: []const u8) ?[]const u8 {
    for ([_][]const u8{ "x64", "x86_64" }) |arch| {
        const path = std.fs.path.join(b.allocator, &.{ root, component, arch }) catch return null;
        if (dirExists(b, path)) return path;
    }
    return null;
}

fn findWindowsVersion(b: *Build, sdk_root: []const u8) ?[]const u8 {
    if (b.option([]const u8, "windows-sdk-version", "Versi Windows SDK, mis. 10.0.26100.0")) |v| return v;

    const include_root = std.fs.path.join(b.allocator, &.{ sdk_root, "Include" }) catch return null;
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, include_root, .{ .iterate = true }) catch return null;
    defer dir.close(b.graph.io);

    var best: ?[]const u8 = null;
    var it = dir.iterate();
    while (it.next(b.graph.io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        if (entry.name.len == 0 or !std.ascii.isDigit(entry.name[0])) continue;
        if (best == null or std.mem.order(u8, entry.name, best.?) == .gt) {
            best = b.allocator.dupe(u8, entry.name) catch continue;
        }
    }
    return best;
}

fn requireWindowsSdk(b: *Build) ?WindowsSdk {
    var sdk_root: ?[]const u8 = b.option([]const u8, "windows-sdk", "Windows SDK root (berisi Include/ dan Lib/)");
    if (sdk_root == null) sdk_root = envOption(b, "WindowsSdkDir");
    if (sdk_root == null) {
        const fail = b.addFail("Windows SDK tidak ditemukan. Berikan -Dwindows-sdk=<path> atau set WindowsSdkDir.");
        b.getInstallStep().dependOn(&fail.step);
        return null;
    }

    const version = findWindowsVersion(b, sdk_root.?) orelse {
        const fail = b.addFail("Tidak bisa mendeteksi versi Windows SDK. Berikan -Dwindows-sdk-version=<versi>.");
        b.getInstallStep().dependOn(&fail.step);
        return null;
    };

    const include_root = std.fs.path.join(b.allocator, &.{ sdk_root.?, "Include", version }) catch @panic("OOM");
    const lib_root = std.fs.path.join(b.allocator, &.{ sdk_root.?, "Lib", version }) catch @panic("OOM");

    var crt_root: ?[]const u8 = b.option([]const u8, "msvc-crt", "Root MSVC CRT (berisi include/ dan lib/x64), mis. hasil xwin crt/");
    if (crt_root == null) crt_root = envOption(b, "MSVC_CRT_DIR");
    var include_crt: ?[]const u8 = null;
    var lib_crt: ?[]const u8 = null;
    if (crt_root) |root| {
        const inc = std.fs.path.join(b.allocator, &.{ root, "include" }) catch @panic("OOM");
        if (!dirExists(b, inc)) {
            const fail = b.addFail("MSVC CRT tidak valid: direktori include/ tidak ditemukan.");
            b.getInstallStep().dependOn(&fail.step);
            return null;
        }
        include_crt = inc;
        lib_crt = findMsvcLibDir(b, root) orelse {
            const fail = b.addFail("MSVC CRT tidak valid: lib/x64 atau lib/x86_64 tidak ditemukan.");
            b.getInstallStep().dependOn(&fail.step);
            return null;
        };
    }

    var lib_ucrt: []const u8 = undefined;
    var lib_um: []const u8 = undefined;
    if (findSdkArchDir(b, lib_root, "ucrt")) |p| {
        lib_ucrt = p;
    } else {
        const fail = b.addFail("Windows SDK tidak valid: Lib/<versi>/ucrt/x64 tidak ditemukan.");
        b.getInstallStep().dependOn(&fail.step);
        return null;
    }
    if (findSdkArchDir(b, lib_root, "um")) |p| {
        lib_um = p;
    } else {
        const fail = b.addFail("Windows SDK tidak valid: Lib/<versi>/um/x64 tidak ditemukan.");
        b.getInstallStep().dependOn(&fail.step);
        return null;
    }

    return .{
        .root = sdk_root.?,
        .version = version,
        .include_ucrt = std.fs.path.join(b.allocator, &.{ include_root, "ucrt" }) catch @panic("OOM"),
        .include_um = std.fs.path.join(b.allocator, &.{ include_root, "um" }) catch @panic("OOM"),
        .include_shared = std.fs.path.join(b.allocator, &.{ include_root, "shared" }) catch @panic("OOM"),
        .lib_ucrt = lib_ucrt,
        .lib_um = lib_um,
        .include_crt = include_crt,
        .lib_crt = lib_crt,
    };
}

pub fn build(b: *Build) void {
    const optimize = b.standardOptimizeOption(.{});

    // Android butuh API level eksplisit saat cross-compile dari Linux/macOS.
    var query = b.standardTargetOptionsQueryOnly(.{});
    if (query.abi != null and query.abi.?.isAndroid() and query.android_api_level == null) {
        query.android_api_level = b.option(u32, "android-api", "Android API level untuk NDK (default: 28)") orelse DEFAULT_ANDROID_API;
    }
    const target = b.resolveTargetQuery(query);

    const platform: Platform = blk: {
        if (target.result.os.tag == .linux and target.result.cpu.arch == .x86_64 and !target.result.abi.isAndroid()) break :blk .linux_x64;
        if (target.result.os.tag == .linux and target.result.cpu.arch == .aarch64 and target.result.abi.isAndroid()) break :blk .android_arm64;
        if (target.result.os.tag == .windows and target.result.cpu.arch == .x86_64) break :blk .windows_x64;
        const fail = b.addFail("Target belum didukung. Pakai: native linux-x64, aarch64-linux-android, atau x86_64-windows-msvc.");
        b.getInstallStep().dependOn(&fail.step);
        const run_step = b.step("run", "Run the game");
        run_step.dependOn(&fail.step);
        return;
    };

    const sdk = acquireCoreLibs(b, platform);

    var android_ndk: ?AndroidNdk = null;
    var win_sdk_opt: ?WindowsSdk = null;
    var include_list: std.ArrayList(LazyPath) = .empty;
    switch (platform) {
        .android_arm64 => {
            android_ndk = requireAndroidNdk(b, query.android_api_level orelse DEFAULT_ANDROID_API);
            if (android_ndk) |ndk| {
                include_list.append(b.graph.arena, lazyAbs(b, std.fs.path.join(b.allocator, &.{ ndk.sysroot, "usr", "include", "aarch64-linux-android" }) catch @panic("OOM"))) catch @panic("OOM");
                include_list.append(b.graph.arena, lazyAbs(b, std.fs.path.join(b.allocator, &.{ ndk.sysroot, "usr", "include" }) catch @panic("OOM"))) catch @panic("OOM");
            }
        },
        .windows_x64 => {
            win_sdk_opt = requireWindowsSdk(b);
            if (win_sdk_opt) |ws| {
                include_list.append(b.graph.arena, lazyAbs(b, ws.include_ucrt)) catch @panic("OOM");
                include_list.append(b.graph.arena, lazyAbs(b, ws.include_um)) catch @panic("OOM");
                include_list.append(b.graph.arena, lazyAbs(b, ws.include_shared)) catch @panic("OOM");
                if (ws.include_crt) |p| include_list.append(b.graph.arena, lazyAbs(b, p)) catch @panic("OOM");
            }
        },
        .linux_x64 => {},
    }
    const system_includes = include_list.items;

    // Aro selalu menambahkan /usr/include pada host Linux. Untuk target non-Linux
    // header glibc yang terseret lewat #include_next bikin error __GLIBC_USE.
    var extra_cflags: []const []const u8 = &.{};
    if (platform != .linux_x64 and b.graph.host.result.os.tag == .linux) {
        extra_cflags = &.{"-D__GLIBC_USE(x)=0"};
    }

    const sdl_translate = b.addTranslateC(.{
        .root_source_file = sdk.include.path(b, "SDL3/SDL.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false, // pakai include path eksplisit, bukan libc host saat cross-compile
    });
    sdl_translate.addCFlags(extra_cflags);
    addSdkIncludes(b, sdl_translate, sdk, system_includes);
    const sdl_mod = sdl_translate.createModule();

    const qjs_translate = b.addTranslateC(.{
        .root_source_file = sdk.include.path(b, "quickjs.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false, // pakai include path eksplisit, bukan libc host saat cross-compile
    });
    qjs_translate.addCFlags(extra_cflags);
    addSdkIncludes(b, qjs_translate, sdk, system_includes);
    const qjs_mod = qjs_translate.createModule();

    const skia_translate = b.addTranslateC(.{
        .root_source_file = b.path("src/c_shim/skia_shim.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false, // pakai include path eksplisit, bukan libc host saat cross-compile
    });
    skia_translate.addCFlags(extra_cflags);
    addSdkIncludes(b, skia_translate, sdk, system_includes);
    const skia_mod = skia_translate.createModule();

    const prana_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = false, // C++ shim dan prebuilt harus memakai ABI toolchain target yang sama.
    });
    prana_mod.addImport("sdl3", sdl_mod);
    prana_mod.addImport("qjs", qjs_mod);
    prana_mod.addImport("skia", skia_mod);

    prana_mod.addLibraryPath(sdk.lib);

    const android_lib_name = b.option([]const u8, "android-lib-name", "Nama library Android tanpa prefix lib/ekstensi .so (default: skena)") orelse "skena";
    var artifact: *Build.Step.Compile = undefined;

    // Cross-compile tidak boleh memakai pkg-config host (mis. freetype2 -> -lfreetype
    // + /usr/include/freetype2 dari Linux).
    const link_opts: Build.Module.LinkSystemLibraryOptions = if (platform == .linux_x64)
        .{}
    else
        .{ .use_pkg_config = .no };

    var shim_step: *Build.Step.Run = undefined;
    var shim_obj: LazyPath = undefined;

    switch (platform) {
        .linux_x64 => {
            // Varian Linux baseline tidak membutuhkan AVX2/BMI2, jadi aman
            // untuk CPU x86-64 lama. Profile GL compatibility dipakai agar
            // Skia tidak memakai glGetStringi yang hanya ada di core profile.
            prana_mod.linkSystemLibrary("SDL3", link_opts);
            prana_mod.linkSystemLibrary("skia", link_opts);
            prana_mod.linkSystemLibrary("qjs", link_opts);
            prana_mod.linkSystemLibrary("freetype2", link_opts);
            prana_mod.linkSystemLibrary("GL", link_opts);
            prana_mod.linkSystemLibrary("gcc_s", link_opts);
            prana_mod.linkSystemLibrary("vulkan", link_opts);
            prana_mod.linkSystemLibrary("m", link_opts);
            prana_mod.linkSystemLibrary("pthread", link_opts);
            prana_mod.linkSystemLibrary("dl", link_opts);
            prana_mod.linkSystemLibrary("rt", link_opts);

            // g++ sistem dipakai supaya ABI C++ sama dengan libskia.a Linux.
            shim_step = b.addSystemCommand(&.{ "g++", "-std=c++20", "-c", "-O2", "-fPIC" });
            shim_step.addPrefixedDirectoryArg("-I", b.path("src"));
            addPrefixedSdkIncludes(shim_step, b, sdk, "-I", system_includes);
            shim_step.addFileArg(b.path("src/c_shim/skia_shim.cpp"));
            shim_step.addArg("-o");
            shim_obj = shim_step.addOutputFileArg("skia_shim.o");
            prana_mod.addObjectFile(shim_obj);
            prana_mod.addObjectFile(b.graph.cwdRelativePath("/usr/lib/libstdc++.so"));

            artifact = b.addExecutable(.{
                .name = "skena",
                .root_module = prana_mod,
            });
        },
        .android_arm64 => {
            const ndk = android_ndk orelse return;
            prana_mod.addLibraryPath(lazyAbs(b, ndk.lib_api));
            prana_mod.addLibraryPath(lazyAbs(b, std.fs.path.dirname(ndk.lib_api) orelse ndk.lib_api));

            prana_mod.linkSystemLibrary("SDL3", link_opts);
            prana_mod.linkSystemLibrary("skia", link_opts);
            prana_mod.linkSystemLibrary("qjs", link_opts);
            prana_mod.linkSystemLibrary("freetype2", link_opts);
            prana_mod.linkSystemLibrary("GLESv3", link_opts);
            // SDL/Skia memanggil eglGetCurrentDisplay(); tanpa NEEDED libEGL.so
            // Android linker gagal saat dlopen("libskena.so").
            prana_mod.linkSystemLibrary("EGL", link_opts);
            // Skia juga memakai entry point GLES1/OES (glColor4f,
            // glBindFramebufferOES, ...), dan SDL audio memakaiSL_IID_*.
            prana_mod.linkSystemLibrary("GLESv1_CM", link_opts);
            prana_mod.linkSystemLibrary("OpenSLES", link_opts);
            prana_mod.linkSystemLibrary("vulkan", link_opts);
            prana_mod.linkSystemLibrary("android", link_opts);
            prana_mod.linkSystemLibrary("log", link_opts);
            prana_mod.linkSystemLibrary("z", link_opts);
            prana_mod.linkSystemLibrary("m", link_opts);
            prana_mod.linkSystemLibrary("dl", link_opts);
            prana_mod.linkSystemLibrary("c++_static", link_opts);
            prana_mod.linkSystemLibrary("c++abi", link_opts);

            // SDLActivity memuat lib<name>.so lalu memanggil simbol SDL_main dari
            // library tersebut. Jangan pernah membangun executable ELF mandiri.
            artifact = b.addLibrary(.{
                .name = android_lib_name,
                .root_module = prana_mod,
                .linkage = .dynamic,
            });

            shim_step = b.addSystemCommand(&.{ ndk.clangxx, "-std=c++20", "-O2", "-fPIC", "-c" });
            shim_step.addPrefixedDirectoryArg("-I", b.path("src"));
            addPrefixedSdkIncludes(shim_step, b, sdk, "-I", system_includes);
            shim_step.addFileArg(b.path("src/c_shim/skia_shim.cpp"));
            shim_step.addArg("-o");
            shim_obj = shim_step.addOutputFileArg("skia_shim.o");
            prana_mod.addObjectFile(shim_obj);

            const sys_include = std.fs.path.join(b.allocator, &.{ ndk.sysroot, "usr", "include", "aarch64-linux-android" }) catch @panic("OOM");
            const libc_config = writeLibCConfig(
                b,
                "android-libc.txt",
                std.fs.path.join(b.allocator, &.{ ndk.sysroot, "usr", "include" }) catch @panic("OOM"),
                sys_include,
                ndk.lib_api,
                "",
                "",
                ndk.lib_api,
            );
            artifact.setLibCFile(libc_config);
        },
        .windows_x64 => {
            const win_sdk = win_sdk_opt orelse return;
            prana_mod.addLibraryPath(lazyAbs(b, win_sdk.lib_ucrt));
            prana_mod.addLibraryPath(lazyAbs(b, win_sdk.lib_um));
            if (win_sdk.lib_crt) |p| prana_mod.addLibraryPath(lazyAbs(b, p));
            if (win_sdk.include_crt) |p| prana_mod.addIncludePath(lazyAbs(b, p));

            prana_mod.linkSystemLibrary("SDL3-static", link_opts);
            prana_mod.linkSystemLibrary("skia", link_opts);
            prana_mod.linkSystemLibrary("qjs", link_opts);
            prana_mod.linkSystemLibrary("freetype2", link_opts);
            // Dependensi SDL3 / Skia saat static linking di Windows.
            // libcpmt dipakai karena Skia dibangun dengan /MT (static CRT C++).
            for ([_][]const u8{
                "user32",  "gdi32",   "winmm",  "imm32",    "ole32",    "oleaut32",
                "shell32", "version", "uuid",   "opengl32", "advapi32", "setupapi",
                "bcrypt",  "crypt32", "ws2_32", "iphlpapi", "winspool", "comdlg32",
                "psapi",   "libcpmt",
            }) |lib| {
                prana_mod.linkSystemLibrary(lib, link_opts);
            }

            const clang_cl = b.option([]const u8, "clang-cl", "Compiler C++ MSVC ABI (default: clang-cl)") orelse "clang-cl";
            // clang-cl ignores /arch:SSE2 on x64; -march=x86-64 is the explicit
            // baseline (SSE2, no AVX/AVX2/AVX-512) for the MSVC-ABI shim.
            shim_step = b.addSystemCommand(&.{ clang_cl, "--target=x86_64-pc-windows-msvc", "/nologo", "/std:c++20", "/EHsc", "/MT", "/O2", "-march=x86-64", "/c" });
            shim_step.addPrefixedDirectoryArg("/I", b.path("src"));
            addPrefixedSdkIncludes(shim_step, b, sdk, "/I", system_includes);
            shim_step.addPrefixedDirectoryArg("/I", lazyAbs(b, win_sdk.include_ucrt));
            shim_step.addPrefixedDirectoryArg("/I", lazyAbs(b, win_sdk.include_um));
            shim_step.addPrefixedDirectoryArg("/I", lazyAbs(b, win_sdk.include_shared));
            if (win_sdk.include_crt) |p| shim_step.addPrefixedDirectoryArg("/I", lazyAbs(b, p));
            shim_step.addFileArg(b.path("src/c_shim/skia_shim.cpp"));
            shim_obj = shim_step.addOutputFileArg2("skia_shim.obj", .{ .prefix = "/Fo" });
            prana_mod.addObjectFile(shim_obj);

            artifact = b.addExecutable(.{
                .name = "skena",
                .root_module = prana_mod,
            });

            const libc_config = writeLibCConfig(
                b,
                "windows-libc.txt",
                win_sdk.include_ucrt,
                win_sdk.include_crt orelse win_sdk.include_um,
                win_sdk.lib_crt orelse win_sdk.lib_ucrt,
                win_sdk.lib_crt orelse win_sdk.lib_ucrt,
                win_sdk.lib_um,
                "",
            );
            artifact.setLibCFile(libc_config);
        },
    }

    b.installArtifact(artifact);

    const run_cmd = b.addRunArtifact(artifact);
    run_cmd.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "Run the game");
    if (platform == .linux_x64) {
        run_step.dependOn(&run_cmd.step);
    } else {
        const fail = b.addFail("Target ini tidak bisa dijalankan dari host. Install libskena.so (Android) atau .exe (Windows) di perangkat target.");
        run_step.dependOn(&fail.step);
    }
}

fn addPrefixedSdkIncludes(step: *Build.Step.Run, b: *Build, sdk: CoreLibs, prefix: []const u8, system_includes: []const LazyPath) void {
    for (system_includes) |p| step.addPrefixedDirectoryArg(prefix, p);
    step.addPrefixedDirectoryArg(prefix, sdk.root);
    step.addPrefixedDirectoryArg(prefix, sdk.include);
    step.addPrefixedDirectoryArg(prefix, sdk.sub(b, "modules"));
    step.addPrefixedDirectoryArg(prefix, sdk.sub(b, "third_party"));
}
