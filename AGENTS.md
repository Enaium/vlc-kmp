# Repository guide for coding agents

## Overview

`vlc-kmp` is a Kotlin Multiplatform binding for libVLC 3.0.24, pinned through
the `vlc/` git submodule at
`6de05adcbaf2e8b85fe86aad4169393098628119`. Artifact versions use
`<kmp-version>-fixed.<libvlc-version>`; the current version is
`1.0.2-fixed.3.0.24`, defined in root `build.gradle.kts`. Bump the left-hand
revision when publishing a new build.

The user-facing README must stay focused on usage and public API. Build,
repository, CI and publishing details belong in this file.

## Project layout

```text
vlc/                     pinned VLC 3.0.24 source submodule (never commit local changes)
scripts/build-vlc-static.sh  builds static VLC, contrib deps and link metadata per target
buildSrc/                Gradle tasks that build/inject the static archive (package cn.enaium.vlc.build)
vlc-kmp/                 the published KMP library
  src/commonMain         public API, events, capabilities
  src/nativeMain         cinterop implementation
  src/jvmMain            JNI implementation + NativeLoader
  src/webMain            HTMLMediaElement implementation
jni/
  vlc_jni.cpp            libVLC JNI bridge
  CMakeLists.txt         links libvlc-full-static.a into one self-contained libvlc_jni library
  jvm/<classifier>/      per-host JNI Java modules
  android-jvm/           Android AAR packaging one libvlc_jni.so per ABI
examples/player/         SDL3 + Dear ImGui player (JVM/native/Android/wasmJs)
examples/player/android  Android JVM player APK
.github/workflows/       test.yml and publish.yml
```

Notes:

- `.gitignore` has `**/build/`; `buildSrc/src/main/kotlin/cn/enaium/vlc/build/`
  is a source directory named `build`. Keep the explicit negations
  `!buildSrc/src/**/build/` and `!buildSrc/src/**/build/**`. Removing them
  makes `VlcStatic.kt` and `VlcStaticTasks.kt` untracked and breaks clean CI.
- `gradle/gradle-daemon-jvm.properties` in a local worktree is generated and
  pins a JDK toolchain that CI does not use; do not commit it unless asked.
- `vlc-kmp/src/nativeMain/kotlin` is added to each native target with
  `kotlin.srcDir` rather than a shared intermediate `nativeMain` source set.
  This keeps `publishKotlinMultiplatformPublication` from compiling every
  native target's cinterop when generating the root metadata module.

## Static VLC compilation

No runtime VLC libraries or runtime archive are shipped. The script builds
everything from the pinned submodule and merges it into one archive per target:

- `vlc` from `vlc/`;
- static contrib deps: FFmpeg (explicitly enabled in `PKGS`/`--enable-ffmpeg`),
  FriBidi, libplacebo, libxml2 and SoXR; Windows skips SoXR and libxml2 (see
  below);
- VLC static libraries and static plugins (`--disable-shared --enable-static
  --disable-vlc`), with a generated static module table (`vlc_static_modules`);
- optional utility filter/visualization modules are pruned like VLC's official
  static build; on Linux and Windows the C++ `adaptive` plugin is also skipped
  because it references libstdc++ symbols newer than K/N's GCC 8/9 sysroots;
- the combined archive must stay LGPL-2.1-or-later: contrib is built with
  `--disable-gpl --disable-sout`, and the module-table loop rejects every
  plugin without the embedded LGPL-2.1-or-later license string. Do not add
  GPL packages or modules (x264/x265, GPL logger modules, etc.), and keep the
  project notices/sources available for LGPL compliance.

Outputs live under `build/vlc-static/<slug>/`:

```text
libvlc-full-static.a
linker-options.txt       ld.lld-compatible options for K/N cinterop
cmake/vlc-static.cmake   CMake tokens for the JNI bridge
vlc-prefix/include/...
```

Each Gradle target lazily invokes the script via `buildVlcStatic<Slug>` tasks.
Override a prebuilt target with `-Pvlc.static.dir.<slug>=/path` or
`VLC_STATIC_DIR_<SLUG>=/path`; `VLC_STATIC_FORCE=1` forces a rebuild.

- **Kotlin/Native:** generated `vlc.def` uses `staticLibraries =
  libvlc-full-static.a`, `libraryPaths = <target dir>` and target link options.
  K/N embeds the archive inside the klib and links final executables directly.
- **JNI (desktop and Android):** CMake links `libvlc-full-static.a` into one
  `libvlc_jni` shared library. Android output has 16 KiB page alignment and is
  copied into the AAR per ABI.
- **JS/Wasm:** no libVLC binary; `webMain` implements the API with
  `HTMLMediaElement`.

### Linux compatibility

- Build Linux static VLC and contrib with `-O2 -fPIC`; `-fPIC` is required when
  the archive is linked into `libvlc_jni.so`.
- Linux ARM64 uses `-mno-outline-atomics`; weak outline-atomic helpers are
  compiled into the archive because K/N's sysroot has GCC 8 libgcc.
- `static-module-list.c` provides weak glibc compatibility wrappers for K/N's
  older sysroot (`__isoc23_*`, `fcntl64`, `getentropy`, `strlcpy`, `strlcat`).
  On Linux x86_64 it also provides a weak `__extendhfdf2` helper for FFmpeg's
  `_Float16` conversions.
- FFmpeg's configure can detect host `liblzma-dev` even when contrib is isolated.
  The script disables it in CMake (`CMAKE_DISABLE_FIND_PACKAGE_LibLZMA`) and
  appends `FFMPEGCONF += --disable-lzma` to the generated contrib `Makefile`
  after `contrib/bootstrap`.
- `LINK_TOKENS` (for K/N ld.lld) must remain plain ld.lld options. Do not put
  GCC-only `-Wl,...` flags there. `-Wl,-Bsymbolic` and
  `-Wl,--exclude-libs,ALL` belong only in `CMAKE_TOKENS` so the JNI DSO binds
  archived symbols locally.
- `libplacebo`'s contrib rule invokes bare `make`; build `.libplacebo` with
  `-j1` before the parallel contrib make to avoid GNU make 4.3+ jobserver pipe
  errors.

### Windows/MSYS2 compatibility

- GitHub `ubuntu-latest`/MSYS2 jobs install MSYS2 inside
  `$RUNNER_TEMP/msys64`, not `C:\msys64`. `BuildVlcStaticTask.findWindowsBash`
  locates `usr/bin/bash.exe` from `$RUNNER_TEMP/msys64`, then `MSYS2_ROOT`,
  then the inherited PATH.
- The script is invoked through that MSYS2 bash as a login shell (`-l`); inside
  the script Windows runs with `MSYSTEM=MINGW64` and
  `PATH=/mingw64/bin:/usr/bin:/bin:$PATH`.
- Windows checkouts must disable CRLF conversion before checkout
  (`git config --global core.autocrlf false`). CRLF in `vlc/configure.ac`
  breaks autoreconf with a spurious `AC_CONFIG_FILES` error at line 4660.
- MSYS2 packages needed by workflows: `base-devel`, `autoconf`, `automake`,
  `libtool`, `pkgconf`, `bison`, `flex`, `gettext`, `python`, `meson`, `nasm`,
  plus `mingw-w64-x86_64-gcc`, `-cmake`, `-ninja`, `-pkgconf`, `-python`,
  `-meson`. The MSYS Python/Meson packages are not usable under
  `MSYSTEM=MINGW64`; install the MinGW variants.
- SoXR's tarball contains a symlink that MSYS2 tar cannot extract without
  Windows developer mode; Windows contrib builds skip SoXR (it is optional).
- Windows also skips libxml2 (`--disable-libxml2`), because libxml2 pulls a
  `stat64` reference absent from Kotlin/Native's older MinGW sysroot.
- VLC configure needs a native C99 build compiler on MSYS2; set `BUILDCC=$CC`
  (gcc) on Windows.
- Windows uses the MSYS2 `/usr/bin/pkg-config` with POSIX contrib paths.
  Native MinGW pkgconf splits `D:/...` values on `:` after VLC's makefiles
  prepend their own POSIX `PKG_CONFIG_PATH`.
- VLC's `tdestroy` is forced to the bundled fallback with
  `ac_cv_func_tdestroy=no`; Windows configure also disables `iconv` so neither
  the JNI DLL nor K/N links against MSYS2's `libiconv`. The DirectShow C++
  plugin is pruned (its `std::deque` symbols are missing from K/N's older
  MinGW libstdc++).
- The static module table provides strong compatibility definitions for
  `__imp___sys_nerr`/`__imp___sys_errlist`, `strndup`, `_getc_nolock`,
  `_putc_nolock`, `_set_errno`, `_timespec64_get`, and the winpthread `*64`
  timed entry points. Keep them strong: COFF `__attribute__((weak))` function
  pointers can be resolved to the wrong target.
- Windows contrib `*pthread*` archives are excluded from the combined archive;
  the JNI link embeds MSYS2's static `libwinpthread.a` with whole-archive, and
  K/N uses its bundled winpthread runtime.
- Native MSYS2 `ar` needs Windows-style paths inside `ar.mri`; the generated
  cinterop `.def` also emits forward-slash `libraryPaths` to avoid Java
  properties escape handling.
- `test.yml` sets `VLC_STATIC_DIR: D:/v` on Windows so MSYS2 `ar` temp files
  stay under short paths. The Windows test job caches the reusable contrib,
  VLC prefix, CMake metadata and linker options keyed by the static VLC script.
- Static VLC on Windows uses `-std=gnu11` (GCC 16 defaults to C23 where VLC's
  `ATOMIC_VAR_INIT` is invalid), `-Wl,--allow-multiple-definition` for COM GUID
  constants repeated across plugins, and `-lssp` for stack protectors.

### Darwin/Android notes

- Desktop JNI modules build only on matching host architecture: arm64 JNI on
  Apple Silicon, x86_64 JNI on Intel. Build `macosX64`/`darwin-x86_64` on the
  Intel runner or via K/N cross-build locally when needed.
- Android builds use NDK `27.0.12077973`, CMake `3.22.1`, and platforms
  `android-36` and `android-37.0` (the example uses compileSdk 37).

## Build requirements

On `PATH`:

- JDK 21
- Kotlin/Native toolchain (downloaded by Gradle)
- host C/C++ compiler for JNI (C++17) and CMake 3.16+
- Android SDK/NDK only for Android targets and the Android example
- static VLC build tools: `make`, `autoconf`, `automake`, `libtool`,
  `pkg-config`, `python3`, `meson`, `ninja`, `nasm`, `git`, `curl`, `tar`,
  `flex`, GNU `bison` 3+, `gettext`
- cross compilers when cross-building: `aarch64-linux-gnu-gcc/g++/binutils`
  and `x86_64-w64-mingw32-gcc/g++/binutils`

No system libVLC installation is required. Android NDK discovery checks
`ANDROID_NDK`, `ANDROID_NDK_HOME`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, then the
SDK `ndk/` directory.

## Build and test

```bash
# host JVM + macOS ARM64 native tests
./gradlew :vlc-kmp:jvmTest :vlc-kmp:macosArm64Test

# compile all native targets (may build their static archives)
./gradlew :vlc-kmp:compileKotlinMacosArm64 \
  :vlc-kmp:compileKotlinMacosX64 \
  :vlc-kmp:compileKotlinLinuxX64 \
  :vlc-kmp:compileKotlinLinuxArm64 \
  :vlc-kmp:compileKotlinMingwX64 \
  :vlc-kmp:compileKotlinAndroidNativeArm64 \
  :vlc-kmp:compileKotlinAndroidNativeArm32 \
  :vlc-kmp:compileKotlinAndroidNativeX64 \
  :vlc-kmp:compileKotlinAndroidNativeX86

# web targets and npm staging
./gradlew :vlc-kmp:compileKotlinJs :vlc-kmp:compileKotlinWasmJs \
  :vlc-kmp:assembleWasmNpm :examples:player:copyWebAssets

# Android AAR and example APK
./gradlew :android-jvm:assembleRelease :examples:player:android:assembleDebug

# desktop examples (see examples/player/README.md for controls/options)
./gradlew :examples:player:jvmRun
SDL_VIDEO_DRIVER=dummy VLC_KMP_FRAMES=30 VLC_KMP_NO_AUDIO=1 \
  VLC_KMP_FILE="$PWD/examples/player/src/commonMain/resources/sample.mp4" \
  ./examples/player/build/bin/macosArm64/debugExecutable/player.kexe

# browser example
./gradlew :examples:player:copyWebAssets
python3 -m http.server -d examples/player/build/browserApp 8080
```

Local macOS verification is authoritative when hosted macOS runners are
unavailable:

```bash
./gradlew :vlc-kmp:jvmTest :vlc-kmp:macosArm64Test
./gradlew :vlc-kmp:macosX64Test          # runs x86_64 test binary via Rosetta when available
./gradlew :examples:player:linkDebugExecutableMacosArm64
SDL_VIDEO_DRIVER=dummy VLC_KMP_FRAMES=30 VLC_KMP_NO_AUDIO=1 \
  VLC_KMP_FILE="$PWD/examples/player/src/commonMain/resources/sample.mp4" \
  ./examples/player/build/bin/macosArm64/debugExecutable/player.kexe
```

## CI workflows

`.github/workflows/test.yml` is dispatched manually with
`gh workflow run test.yml --ref main`. Jobs:

- macOS ARM64 (`macos-15`): publishes metadata/JVM/macOS ARM64/js/wasmJs klibs
  and darwin-aarch64 JNI to Maven Local; runs JVM/macOS native tests and the
  headless player.
- macOS x64 (`macos-15-intel`): macosX64 klib + darwin-x86_64 JNI, JVM/native
  tests.
- Linux x64 (`ubuntu-latest`): linuxX64/linuxArm64/mingwX64 klibs and
  linux-x86_64 JNI; JVM/linuxX64 tests; cross-links Linux arm64 and MinGW
  tests; JVM/native player.
- Linux arm64 (`ubuntu-24.04-arm`): linux-aarch64 JNI and JVM tests only. K/N
  does not support linux-aarch64 as a host, so do not run K/N compile/tests
  there; linuxArm64 klib is built on Linux x64.
- Windows (`windows-latest` + MSYS2 MINGW64): Windows JNI publication to Maven
  Local, mingwX64 compile and test link, JVM tests.
- Android: four androidNative klibs, Android AAR, player APK.
- Web (Node 22): compile js/wasmJs, copy browser assets, wasmJs browser
  distribution, npm pack/publish dry-run in `vlc-kmp/build/npm`.

All checkout steps first rewrite GitHub SSH URLs to HTTPS and set
`core.autocrlf=false`. All jobs need `secrets.SIGNING_KEY`, and Maven Local
publishing jobs also need `SIGNING_KEY_ID`/`SIGNING_PASSWORD`.

Hosted macOS runners may queue or cancel without capacity. Per project
direction, do not block verification on macOS Action availability; verify
macOS locally instead. The macOS jobs remain in workflows for when runners are
available.

## Publishing

`.github/workflows/publish.yml` is dispatched with
`gh workflow run publish.yml --ref main`. Each target is published exactly
once from a compatible runner:

- `macos-15`: metadata + JVM + macosArm64 + darwin-aarch64 JNI
- `macos-15-intel`: macosX64 + darwin-x86_64 JNI
- `ubuntu-latest`: linuxX64 + linuxArm64 + mingwX64 klibs + linux-x86_64 JNI
- `ubuntu-24.04-arm`: linux-aarch64 JNI
- `windows-latest`: windows-x86_64 JNI
- `ubuntu-latest`: Android native klibs, Android AAR, android-jvm AAR
- `ubuntu-latest`: js + wasmJs klibs

Required repository secrets: `MAVEN_CENTRAL_USERNAME`,
`MAVEN_CENTRAL_PASSWORD`, `SIGNING_KEY` (base64 binary `.gpg` ring),
`SIGNING_KEY_ID`, `SIGNING_PASSWORD`.

The npm package `@enaium/vlc-kmp` is published locally, not by the publish
action: `./gradlew :vlc-kmp:publishWasmNpm` with `-Pnpm.publish.key=<token>`,
`npm.publish.key` in Gradle properties, or `NODE_AUTH_TOKEN`. Use
`-Pnpm.publish.dryRun=true` to validate staging. Npm staging lives in
`vlc-kmp/build/npm`.

## Constraints and verification notes

- Do not reintroduce runtime `libvlc.so`/`libvlccore` packaging, extraction,
  rpath or plugin path setup. Native klibs embed `libvlc-full-static.a`; JNI
  artifacts ship one self-contained `libvlc_jni` library per classifier/ABI.
- Keep `vlc/` submodule pinned and clean; do not commit generated files inside
  it.
- Preserve the static archive's weak compatibility symbols and symbol-binding
  flags; they are required for K/N sysroot and Linux JNI links.
- Keep the distributed bindings, JNI bridge and embedded static VLC archive
  LGPL-2.1-or-later. The static module table deliberately excludes GPL-only
  VLC plugins; do not reintroduce them.
- UI changes must be checked in the real example surface (headless native/JVM
  player and browser bundle) in addition to tests.
- Run the narrowest Gradle tasks covering a change; after final edits, verify
  with the affected platform tests/links and the example smoke runs.
