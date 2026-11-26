const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const sdl_translate = b.addTranslateC(.{
        .root_source_file = b.path("libs/include/SDL3/SDL.h"),
        .target = target,
        .optimize = optimize,
    });
    sdl_translate.addIncludePath(b.path("libs/include"));
    const sdl_mod = sdl_translate.createModule();

    const qjs_translate = b.addTranslateC(.{
        .root_source_file = b.path("libs/include/quickjs.h"),
        .target = target,
        .optimize = optimize,
    });
    qjs_translate.addIncludePath(b.path("libs/include"));
    const qjs_mod = qjs_translate.createModule();

    const skia_translate = b.addTranslateC(.{
        .root_source_file = b.path("src/c_shim/skia_shim.h"),
        .target = target,
        .optimize = optimize,
    });
    const skia_mod = skia_translate.createModule();

    const prana_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = false, // Mencegah Zig menyuntikkan libc++ (std::__1)
    });

    prana_mod.addImport("sdl3", sdl_mod);
    prana_mod.addImport("qjs", qjs_mod);
    prana_mod.addImport("skia", skia_mod);

    prana_mod.addLibraryPath(b.path("libs/lib/linux-x64"));

    prana_mod.linkSystemLibrary("SDL3", .{});
    prana_mod.linkSystemLibrary("skia", .{});
    prana_mod.linkSystemLibrary("qjs", .{});
    prana_mod.linkSystemLibrary("freetype2", .{});
    prana_mod.linkSystemLibrary("GL", .{});
    prana_mod.linkSystemLibrary("gcc_s", .{});
    prana_mod.linkSystemLibrary("vulkan", .{});
    prana_mod.linkSystemLibrary("m", .{});
    prana_mod.linkSystemLibrary("pthread", .{});
    prana_mod.linkSystemLibrary("dl", .{});
    prana_mod.linkSystemLibrary("rt", .{});

    // Kompilasi skia_shim.cpp memakai g++ sistem agar ABI C++ sama persis dengan libskia.a
    const shim_step = b.addSystemCommand(&.{ "g++", "-std=c++20", "-c", "-O2", "-fPIC" });
    shim_step.addPrefixedDirectoryArg("-I", b.path("src"));
    shim_step.addPrefixedDirectoryArg("-I", b.path("libs"));
    shim_step.addPrefixedDirectoryArg("-I", b.path("libs/include"));
    shim_step.addFileArg(b.path("src/c_shim/skia_shim.cpp"));
    shim_step.addArg("-o");
    const shim_obj = shim_step.addOutputFileArg("skia_shim.o");
    prana_mod.addObjectFile(shim_obj);
    prana_mod.addObjectFile(b.graph.cwdRelativePath("/usr/lib/libstdc++.so"));

    const exe = b.addExecutable(.{
        .name = "skena",
        .root_module = prana_mod,
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "Run the game");
    run_step.dependOn(&run_cmd.step);
}
