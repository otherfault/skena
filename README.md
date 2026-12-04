# Skena

Build lintas platform memakai prebuilt SDK dari
[otherfault/SkenaCoreLibs](https://github.com/otherfault/SkenaCoreLibs).

## Build native (Linux x64)

```sh
zig build
zig build run
zig build -Doptimize=ReleaseSafe
```

Secara default memakai SDK hasil `bun run sdk` di `corelibs/linux`
(`include/`, `lib/`, `modules/`, `third_party/`). Jika belum ada, `zig build`
akan mengunduh bundle Linux dari release `latest` ke cache build.

Arsip Linux resmi (`skena-sdk-linux-x64-baseline.tar.gz`) dibangun untuk
x86-64 baseline, jadi aman dipakai di CPU tanpa AVX2/BMI2 (mis. Intel
i3-3217U yang hanya punya AVX). `bun run sdk` memverifikasi SHA-256 dari
release sebelum mengekstrak, dan tidak ada patch instruksi biner. Jendela
Linux tetap memakai OpenGL compatibility profile supaya Skia tidak memakai
`glGetStringi` yang hanya ada di core profile.

## File I/O

Semua akses file melewati `src/fileutils.zig` berbasis SDL
(`SDL_LoadFile`, `SDL_IOFromFile`, `SDL_GetPathInfo`, `SDL_GetBasePath`,
`SDL_GetPrefPath`). Jadi path relatif, separator Windows, dan Android
`assets/` ditangani SDL, bukan `std.fs`. Font default juga mengikuti aturan ini:
jika font sistem tidak tersedia (Android), engine memuat
`assets/fonts/Roboto.ttf` lewat SDL lalu mendaftarkannya dari memori.

## Skala UI (logical/CSS px)

Ukuran widget, `fontSize`, dan koordinat input memakai unit logis/CSS px.
`src/platform/window.zig` mengambil ukuran framebuffer physical lewat
`SDL_GetWindowSizeInPixels()` dan faktor density dari
`SDL_GetWindowDisplayScale()`. Layout memakai `pixel_size / density`,
sedangkan Skia menggambar ke framebuffer physical dengan matriks yang
diskalakan Density tersebut (juga untuk surface offscreen, supaya teks tetap
tajam). Dengan begitu `.fontSize(18)` punya ukuran fisik yang sama di desktop
dan HP, bukan 18 pixel fisik yang terlihat kecil di layar berdensitas tinggi.

## Seleksi teks

`control.Text(...).selectable(true)` dan `control.Input(...)` mendukung
seleksi dengan mouse maupun long-press sentuhan. Di layar sentuh, teks biasa
tidak langsung terseleksi saat disentuh: setelah jari diam selama ±350 ms dan
belum bergerak lebih dari 10 px, kata di bawah jari dipilih. Gestur yang lebih
cepat/bergeser dibiarkan untuk `List().scrollable(true)`, sehingga daftar bisa
di-scroll tanpa mem-blok teks.

Dua handle bulatan (lingkaran di awal dan akhir rentang) bisa diseret untuk
mengatur seleksi. Handle sedikit diperbesar supaya mudah dipegang di layar
sentuh. Popup engine-native menampilkan Cut, Copy, Paste, dan Select All di
dekat ujung seleksi; popup ini digambar setelah compose offscreen dan memakai
koordinat logis yang sama dengan widget. Saat handle atau popup dipakai, gestur
tersebut dikunci supaya List tidak ikut meng-scroll.

### IME / keyboard

`control.Input()` otomatis membuka keyboard saat fokus. Tata letak keyboard,
area saran, dan posisi caret dikirim ke SDL lewat `SDL_SetTextInputArea`, jadi
gestur typing/Suggestion bar mengikuti posisi Input. Teks yang sedang disusun
IME (preedit) ditampilkan bergaris bawah di caret sebelum akhirnya masuk buffer.

Properti IME bisa diatur dari JS:

```js
control.Input()
  .imeType("email")          // text | name | email | username | password | number
  .capitalize("sentences")   // none | sentences | words | letters
  .autocorrect(true);
```

`.password(true)` otomatis memakai keyboard password tersembunyi.

### Tinggi Input (lines / minLines / maxLines)

`control.Input().lines(n)` menggantikan `rows(n)` lama: tinggi Input tepat `n`
baris. Untuk tinggi yang bisa tumbuh mengikuti isi teks, atur rentangnya:

```js
control.Input()
  .multiline(true)
  .lines(2)       // tinggi awal / minimum 2 baris
  .maxLines(6);   // tumbuh sampai 6 baris, setelah itu digulir
```

Jika `minLines` dan `maxLines` berbeda, tinggi dihitung dari jumlah baris
aktif hasil wrapping dan dibatasi rentang tersebut. `minLines(n)` menaikkan
`maxLines` bila perlu, dan `maxLines(n)` menurunkan `minLines` bila perlu.

Gunakan `onSelect` untuk menerima teks yang sedang dipilih. Callback dipanggil
setiap kali rentang seleksi berubah, dengan string kosong ketika seleksi
dibersihkan:

```js
control.Text("Teks yang bisa diblok")
  .selectable(true)
  .onSelect((selected) => console.log("dipilih:", selected));

control.Input()
  .multiline(true)
  .onSelect((selected) => console.log("seleksi input:", selected));
```

Cut memotong teks terpilih ke clipboard sekaligus menghapusnya dari Input,
lalu memicu `onChange` dan `onSelect("")`.

## Build Android arm64

```sh
zig build -Dtarget=aarch64-linux-android
# opsional: -Dandroid-lib-name=<nama> (default: skena)
```

- Android SDK dicari dari `-Dandroid-sdk`, `$ANDROID_SDK_ROOT`,
  `$ANDROID_HOME`, lalu `~/Android/Sdk`. NDK versi terbaru di dalam
  `<sdk>/ndk/` dipilih otomatis.
- API level default `28` (Zig 0.17 membutuhkan `preadv64`/`pwritev64`).
  Bisa diubah lewat `-Dandroid-api=<level>` atau
  `-Dtarget=aarch64-linux-android.<level>`.
- C++ shim dikompilasi dengan `aarch64-linux-android<api>-clang++` agar
  ABI-nya sama dengan `libskia.a` Android.
- Link Android menyertakan `libEGL.so`, `libGLESv1_CM.so`, dan
  `libOpenSLES.so` supaya `dlopen("libskena.so")` tidak gagal mencari
  `eglGetCurrentDisplay`, entry point GLES1/OES, atau `SL_IID_*`.
- Untuk Android, window memakai OpenGL ES 3.0 profil `ES` (bukan desktop
  `CORE`); shim juga menyediakan `std::__ndk1::__hash_memory` yang dibutuhkan
  `libskia.a` tapi tidak ada di NDK r28c.
- Hasil: `zig-out/lib/libskena.so` (atau `lib<nama>.so` jika
  `-Dandroid-lib-name` dipakai). Ini **bukan** executable mandiri, melainkan
  native library yang dimuat `SDLActivity` dan mengekspor `SDL_main`.
  `zig build run` tidak menjalankan library ini dari host.
- Untuk mengemasnya ke APK, lihat bagian **Build APK Android** di bawah.

## Build APK Android

Proyek Gradle ada di `android/`. `MainActivity` adalah subclass `SDLActivity`
yang hanya memuat `libskena.so` (SDL3 sudah di-link statis), lalu memanggil
`SDL_main()`. `assets/main.js` dari root repo di-packaging sebagai
`assets/main.js` di APK dan dibaca lewat `SDL_IOFromFile()`.

```sh
# 1. build native library (ARM64)
zig build -Dtarget=aarch64-linux-android

# 2. build APK saja (tanpa install / tanpa emulator)
cd android
JAVA_HOME=/path/to/jdk ./gradlew assembleDebug
# hasil: app/build/outputs/apk/debug/app-debug.apk
```

Task Gradle `copySkenaNativeLib` otomatis menyalin `zig-out/lib/libskena.so`
ke `build/skenaJniLibs/arm64-v8a/libskena.so` sebelum `preBuild`, dan akan
gagal dengan pesan jelas bila library belum dibangun. `local.properties`
harus berisi `sdk.dir=<Android SDK>`.

Cek isi APK:

```sh
unzip -l app/build/outputs/apk/debug/app-debug.apk \
  | grep -E 'assets/main.js|lib/arm64-v8a/libskena.so'
```

## Build Windows x64 (MSVC ABI)

```sh
zig build -Dtarget=x86_64-windows-msvc \
  -Dcorelibs=corelibs/windows \
  -Dwindows-sdk=/path/to/Windows/Kits/10 \
  -Dmsvc-crt=/path/to/MSVC/14.44.35207
```

- `-Dwindows-sdk` harus pointed ke root yang berisi `Include/<versi>/`
  dan `Lib/<versi>/`. Versi terbaru dipilih otomatis, atau set lewat
  `-Dwindows-sdk-version=10.0.26100.0`. Bisa juga memakai env
  `WindowsSdkDir`.
- `-Dmsvc-crt` (atau env `MSVC_CRT_DIR`) pointed ke root MSVC yang berisi
  `include/` dan `lib/x64` (atau `lib/x86_64`), mis. hasil `xwin splat`.
  Windows SDK saja tidak cukup karena header STL (`vcruntime.h`, `<vector>`,
  dst.) dan `libcmt.lib`/`libcpmt.lib` berasal dari MSVC.
- `clang-cl` harus tersedia di `PATH` (bisa diganti lewat
  `-Dclang-cl=/path/to/clang-cl`). Shim memakai ABI MSVC dengan static CRT
  (`/MT`, `-march=x86-64`, `/EHsc`) agar cocok dengan `.lib` bundle Windows.
- Bundle Windows dibangun dengan `/arch:SSE2`, static CRT, dan
  `/d2Qvec-sse2only` supaya aman di CPU x64 lama (AVX tanpa AVX2/BMI2).
  MSVC 19.52 masih bisa mengubah perkalian 64-bit menjadi AVX-512
  `vpmullq` meski `/arch:SSE2`; switch tersebut menahan auto-vectorizer di
  SSE2. Kernel SIMD yang lebih baru tetap ada, tetapi hanya dipanggil lewat
  runtime dispatch (Skia, SDL3, Box2D).
- Hasil: `zig-out/bin/skena.exe`.

### Toolchain lokal tanpa Visual Studio

Di Linux, MSVC CRT + Windows SDK bisa disiapkan dengan
[xwin](https://github.com/Jake-Shadle/xwin):

```sh
xwin --accept-license --cache-dir ~/.local/xwin-cache \
  splat --output ~/.local/xwin

zig build -Dtarget=x86_64-windows-msvc -Dcorelibs=corelibs/windows \
  -Dwindows-sdk=$HOME/.local/xwin/sdk \
  -Dmsvc-crt=$HOME/.local/xwin/crt
```

`xwin splat` menghasilkan `sdk/` (Windows SDK) dan `crt/` (MSVC CRT/STL).
Untuk menjalankan hasil build di Linux, Wine cukup:

```sh
WINEPREFIX=~/.local/wineprefix wine zig-out/bin/skena.exe
```

## Prebuilt SDK

Release `latest` sudah tersedia di
`https://github.com/otherfault/SkenaCoreLibs/releases/tag/latest` dengan aset:

- `skena-sdk-android-arm64.zip`
- `skena-sdk-windows-x64.zip`
- `skena-sdk-linux-x64.tar.gz`
- `skena-sdk-wasm.zip`

### Unduh otomatis dengan Bun

```sh
bun install                       # sekali, untuk @types/bun
bun run sdk                       # default: android + windows + linux
bun run sdk:android
bun run sdk:windows
bun run sdk:linux
bun run sdk:all                   # termasuk wasm
bun scripts/download-corelibs.js linux --out corelibs
```

Skrip `scripts/download-corelibs.js`:

- mengambil metadata aset + digest SHA-256 dari GitHub API,
- menyimpan arsip di `corelibs/.cache/` dan melewati download bila checksum
  masih cocok,
- mengekstrak ke `corelibs/<target>/` (`include/`, `lib/`, `modules/`,
  `third_party/`),
- mendukung `--force` untuk unduh/ekstrak ulang dan `GITHUB_TOKEN` bila
  kena rate limit API.

Contoh build setelah SDK diunduh:

```sh
zig build -Dtarget=aarch64-linux-android -Dcorelibs=corelibs/android
zig build -Dtarget=x86_64-windows-msvc -Dcorelibs=corelibs/windows \
  -Dwindows-sdk=/path/to/Windows/Kits/10 -Dmsvc-crt=/path/to/MSVC/14.44.35207
zig build -Dcorelibs=corelibs/linux
```

Tanpa `-Dcorelibs`, `zig build` memakai `corelibs/<platform>` jika sudah ada.
Jika belum ada, bundle diunduh otomatis untuk ketiga target yang didukung.
Skrip Bun berguna untuk mengisi `corelibs/` lebih awal, verifikasi checksum,
atau bekerja tanpa akses jaringan saat build.
