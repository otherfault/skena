# Skena

Build lintas platform memakai prebuilt SDK dari
[otherfault/SkenaCoreLibs](https://github.com/otherfault/SkenaCoreLibs).

## Build native (Linux x64)

```sh
zig build
zig build run
zig build -Doptimize=ReleaseSafe
```

Secara default memakai header di `libs/include` dan library di
`libs/lib/linux-x64`.

## Build Android arm64

```sh
zig build -Dtarget=aarch64-linux-android
# opsional: -Dandroid-lib-name=<nama> (default: main)
```

- Android SDK dicari dari `-Dandroid-sdk`, `$ANDROID_SDK_ROOT`,
  `$ANDROID_HOME`, lalu `~/Android/Sdk`. NDK versi terbaru di dalam
  `<sdk>/ndk/` dipilih otomatis.
- API level default `28` (Zig 0.17 membutuhkan `preadv64`/`pwritev64`).
  Bisa diubah lewat `-Dandroid-api=<level>` atau
  `-Dtarget=aarch64-linux-android.<level>`.
- C++ shim dikompilasi dengan `aarch64-linux-android<api>-clang++` agar
  ABI-nya sama dengan `libskia.a` Android.
- Hasil: `zig-out/lib/libmain.so` (atau `lib<nama>.so` jika
  `-Dandroid-lib-name` dipakai). Ini **bukan** executable mandiri, melainkan
  native library yang dimuat `SDLActivity`. Letakkan di
  `app/src/main/jniLibs/arm64-v8a/libmain.so` (atau sesuaikan
  `System.loadLibrary("main")` di activity).
- Library mengekspor `SDL_main`, yang dipanggil SDL setelah activity siap.
  `zig build run` tidak menjalankan library ini dari host.

## Build Windows x64 (MSVC ABI)

```sh
zig build -Dtarget=x86_64-windows-msvc -Dwindows-sdk=/path/to/Windows/Kits/10
```

- `-Dwindows-sdk` harus pointed ke root yang berisi `Include/<versi>/`
  dan `Lib/<versi>/`. Versi terbaru dipilih otomatis, atau set lewat
  `-Dwindows-sdk-version=10.0.26100.0`. Bisa juga memakai env
  `WindowsSdkDir`.
- `clang-cl` harus tersedia di `PATH` (bisa diganti lewat
  `-Dclang-cl=/path/to/clang-cl`). Shim tetap memakai ABI MSVC (`/MD`,
  `/EHsc`) supaya cocok dengan `.lib` dari bundle Windows.
- Hasil: `zig-out/bin/skena.exe`.

## Prebuilt SDK

Secara default bundle diunduh dari:

- Android: `skena-sdk-android-arm64.zip`
- Windows: `skena-sdk-windows-x64.zip`

di `https://github.com/otherfault/SkenaCoreLibs/releases/latest`.

> Release `latest` belum tersedia saat ini. Sementara itu, unduh/ekstrak
> bundle secara manual dan berikan lokasinya:
>
> ```sh
> zig build -Dtarget=aarch64-linux-android -Dcorelibs=/path/to/skena-sdk-android-arm64
> zig build -Dtarget=x86_64-windows-msvc -Dcorelibs=/path/to/skena-sdk-windows-x64 \
>   -Dwindows-sdk=/path/to/Windows/Kits/10
> ```
>
> Direktori `-Dcorelibs` harus berisi `include/` dan `lib/`. Opsi ini juga
> bisa dipakai untuk build Linux jika ingin memakai bundle Linux.
