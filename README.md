# vlc-kmp

Kotlin Multiplatform bindings for **libVLC 3.0.24**, with one public API across
desktop, Android and the browser.

The repository pins VLC at commit
`6de05adcbaf2e8b85fe86aad4169393098628119` (VLC 3.0.24) through the
`vlc` git submodule.
Native/JVM bindings use the libVLC C ABI; `js` and `wasmJs` implement the same
playback surface on `HTMLMediaElement`.

Desktop JVM artifacts link one self-contained `libvlc_jni` dynamic library
containing libVLC, libvlccore, static plugins and their static third-party
dependencies. Desktop and Android Native klibs embed the static
`libvlc-full-static.a` archive directly (Kotlin/Native cinterop
`staticLibraries`). Android JVM packages one self-contained `libvlc_jni.so` per
ABI. No dynamic runtime archive, extraction, rpath setup or manual library copy
is required anywhere.

## Platform matrix

| Platform | Kotlin target | Binding | Artifact |
| --- | --- | --- | --- |
| macOS Apple Silicon | `macosArm64` | cinterop | klib |
| macOS Intel | `macosX64` | cinterop | klib |
| Linux x86_64 | `linuxX64` | cinterop | klib |
| Linux ARM64 | `linuxArm64` | cinterop | klib |
| Windows x86_64 | `mingwX64` | cinterop | klib |
| Desktop JVM | `jvm` | JNI bridge | jar + per-host JNI jar |
| Android JVM | `android` | JNI bridge | AAR (4 ABIs) |
| Android ARM64 | `androidNativeArm64` | cinterop | klib |
| Android ARMv7 | `androidNativeArm32` | cinterop | klib |
| Android x86_64 | `androidNativeX64` | cinterop | klib |
| Android x86 | `androidNativeX86` | cinterop | klib |
| Browser JS | `js` | HTMLMediaElement | klib |
| Browser Wasm | `wasmJs` | HTMLMediaElement | klib + npm package |

```mermaid
flowchart TB
    API["commonMain public API<br/>VlcEngine · VlcMedia · VlcMediaPlayer · Flow&lt;VlcEvent&gt;"]
    NATIVE["nativeMain<br/>cinterop → libvlc C ABI"]
    JVM["jvmMain / androidMain<br/>JNI → libvlc C ABI"]
    WEB["webMain<br/>js / wasmJs → HTMLMediaElement"]
    VLC["libVLC 3.0.24 + plugins"]
    BROWSER["Browser media stack"]

    API --> NATIVE --> VLC
    API --> JVM --> VLC
    API --> WEB --> BROWSER
```

## Repository layout

- `vlc/` — pinned VLC source submodule.
- `scripts/build-vlc-static.sh` — builds static libVLC, static plugins and
  static contrib dependencies for each target and combines them into
  `libvlc-full-static.a`.
- `vlc-kmp/` — the multiplatform library.
- `buildSrc/` — Gradle tasks that build/inject the static libVLC archive into
  JNI and cinterop klibs.
- `jni/vlc_jni.cpp` — libVLC JNI bridge linked directly into one
  self-contained dynamic library.
- `jni/jvm/<classifier>/` — per-host JNI artifacts containing only
  `libvlc_jni` + linked static VLC, published to Maven Central.
- `jni/android-jvm/` — Android AAR packaging one self-contained
  `libvlc_jni.so` per ABI.
- `examples/player/` — SDL3 + Dear ImGui player for JVM, native, Android and wasm.
- `.github/workflows/` — build/test and publish pipelines.

## Versioning

Published artifacts use `<kmp-version>-fixed.<upstream-version>`, for example
`1.0.0-fixed.3.0.24`: `1.0.0` is this KMP module's version and `3.0.24` is the
pinned libVLC release.

## Using the library

### Common API

```kotlin
val engine = Vlc.create(listOf("--no-video-title-show"))
val media = engine.createMedia("/path/to/movie.mp4")
val player = engine.createMediaPlayer()

player.media = media
player.setVideoSink { frame ->
    // frame.pixels is RV32, reused by libVLC; the negotiated frame size is
    // frame.width x frame.height. Copy the pixels if they are retained.
    renderer.upload(frame.pixels, frame.pitch)
}
player.play()

// Events are buffered by a shared flow; collection is not required for playback.
player.events.collect { event ->
    when (event) {
        is VlcEvent.PlayerTimeChanged -> println(event.time)
        is VlcEvent.PlayerEndReached -> println("done")
        else -> Unit
    }
}

player.close()
media.close()
engine.close()
```

`VlcCapabilities` distinguishes native libVLC from the browser backend:
`nativeLibVlc`, `softwareVideoCallbacks`, `snapshot`, `rendererDiscovery`,
`protocols`, etc. The browser backend reports the actual subset it implements
rather than silently accepting unsupported calls.

### Static VLC build and linking

`scripts/build-vlc-static.sh` compiles VLC 3.0.24 from the pinned source
together with static contrib libraries (FFmpeg, fribidi, libxml2, libplacebo,
soxr and their dependencies) using `--disable-shared --enable-static
--disable-vlc`. It builds a static module table (`vlc_static_modules`), links
the plugin archives together with `libvlc.a`, `libvlccore.a` and contrib
archives, and writes `libvlc-full-static.a` plus linker metadata. Optional
utility filter/visualization modules are pruned like VLC's official static
build to avoid duplicate symbols and keep the archive smaller. On Linux and
Windows the optional C++ adaptive streaming plugin is also omitted because it
references libstdc++ symbols newer than the GCC 8/9 runtimes bundled with
Kotlin/Native's native sysroots.

Each Gradle task lazily invokes the script for its target under
`build/vlc-static/<target>/`:

- **JNI** (`vlc-kmp-jni-jvm-*` and Android AAR): CMake links
  `libvlc-full-static.a` into **one** `libvlc_jni` shared library. The result
  depends only on OS system libraries/frameworks; there is no `libvlc.so`,
  `vlc-runtime.zip`, extraction step, plugin path or rpath setup.
- **Kotlin/Native** (`macosArm64`, `macosX64`, `linuxX64`, `linuxArm64`,
  `mingwX64`, `androidNative*`): the generated cinterop definition uses
  `staticLibraries = libvlc-full-static.a` and `libraryPaths = <target dir>`
  plus the target's linker options. Kotlin/Native embeds the archive directly
  in the target klib (`default/targets/<target>/included/`), and final
  executables link it statically. `-u vlc_static_modules` ensures the static
  plugin table is retained by ELF/COFF linkers as well as Mach-O.

The generated build outputs contain:

```text
build/vlc-static/<slug>/
  libvlc-full-static.a
  linker-options.txt
  cmake/vlc-static.cmake
  vlc-prefix/include/...
```

Override a prebuilt target with
`-Pvlc.static.dir.<slug>=/path` or `VLC_STATIC_DIR_<SLUG>=/path` (for example
`vlc.static.dir.macos-arm64`); `VLC_STATIC_FORCE=1` rebuilds a cached target.
`vlc-kmp-jni-jvm-*` jars contain only `cn/enaium/vlc/native/<classifier>/libvlc_jni`
and `NativeLoader` loads that single shared library (extracting just the
library file from the jar to a temp directory when needed).

### Android

```kotlin
implementation("cn.enaium.vlc:vlc-kmp:1.0.0-fixed.3.0.24")
```

The Android AAR no longer depends on `org.videolan.android:libvlc-all`. Each
ABI (`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`) gets one self-contained
`libvlc_jni.so` with libvlc, libvlccore, plugins and static dependencies linked
in. `libvlc-all`'s separate `libvlc.so` is not packaged.

For `androidNative*` targets the klib embeds the matching static
`libvlc-full-static.a` archive using Kotlin/Native cinterop `staticLibraries`,
exactly like the desktop native targets.

### Browser

`js` and `wasmJs` expose the same interfaces. `Vlc.create()` creates a hidden
`<video>`; `VlcWeb.create(video)` uses an existing element:

```kotlin
val engine = VlcWeb.create(document.getElementById("video") as HTMLVideoElement)
val player = engine.createMediaPlayer()
player.media = engine.createMedia("movie.mp4")
player.play()
```

This is a browser media backend, not a libVLC-for-Wasm port. It supports the
protocol and codec set of the browser; libVLC-only filters, renderers,
snapshots and software frame callbacks return `false` from
`VlcCapabilities.nativeLibVlc == false`.

The wasm artifact is published as `@enaium/vlc-kmp` and exports a small
JavaScript facade (`createEngine`, `createMedia`, `createPlayer`, `load`,
`play`, `pause`, `seek`, `closePlayer`, ...).

## Examples

The example is a compact player with a video area, load field, play/pause,
stop, mute, volume, seek bar, time display and keyboard shortcuts.

### JVM

```bash
./gradlew :examples:player:jvmRun
./gradlew :examples:player:jvmRun --args="--file /path/to/movie.mp4"
SDL_VIDEO_DRIVER=dummy ./gradlew :examples:player:jvmRun --args="--no-audio --frames 300"
```

### Kotlin/Native

```bash
./gradlew :examples:player:linkDebugExecutableMacosArm64
SDL_VIDEO_DRIVER=dummy VLC_KMP_FRAMES=120 VLC_KMP_NO_AUDIO=1 \
  VLC_KMP_FILE="$PWD/examples/player/src/commonMain/resources/sample.mp4" \
  ./examples/player/build/bin/macosArm64/debugExecutable/player.kexe
```

The native example links the static VLC archive embedded in the
`vlc-kmp` klib. There is no `vlc-runtime/` directory, rpath or plugin
environment variable: the executable is self-contained (apart from OS system
libraries such as macOS frameworks).

### Android

```bash
./gradlew :examples:player:android:assembleDebug
adb install examples/player/android/build/outputs/apk/debug/android-debug.apk
```

The APK contains SDL, ImGui and one self-contained `libvlc_jni.so` per ABI
(`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`) with libVLC, plugins and static
dependencies linked in; no separate `libvlc.so` is packaged.

### Browser

```bash
./gradlew :examples:player:copyWebAssets
python3 -m http.server -d examples/player/build/browserApp 8080
```

Open `http://localhost:8080`. The page loads the bundled `sample.mp4`; the
canvas is SDL/ImGui and the `<video>` element is positioned underneath by Kotlin.

## Building from source

```bash
git submodule update --init --recursive
./gradlew build
```

Requirements:

- JDK 21
- Kotlin/Native toolchain downloaded by Gradle
- Android SDK with NDK 27+ and `compileSdk 37` for the example (library targets use 36)
- CMake 3.16+ and a C++17 compiler for the JNI bridge
- Static VLC build prerequisites: `make`, autoconf/automake/libtool, `pkg-config`,
  `python3`, `meson`, `nasm`, `git`, `curl`, `tar`, flex, GNU `bison` 3+,
  gettext/autopoint, C/C++ compiler
  (Xcode clang on macOS, GCC/Clang on Linux, MinGW on Windows), and optional
  cross compilers (`aarch64-linux-gnu-gcc`, `x86_64-w64-mingw32-g++`) when
  building those targets on another host. No system VLC installation is needed.
- For Android/build targets, the Android NDK is discovered from `ANDROID_NDK`,
  `ANDROID_HOME`, or `local.properties`.

Useful checks:

```bash
./gradlew :vlc-kmp:jvmTest
./gradlew :vlc-kmp:compileKotlinMacosArm64
./gradlew :vlc-kmp:compileKotlinLinuxX64 :vlc-kmp:compileKotlinLinuxArm64
./gradlew :vlc-kmp:compileKotlinMingwX64
./gradlew :vlc-kmp:compileKotlinAndroidNativeArm64
./gradlew :vlc-kmp:compileKotlinJs :vlc-kmp:compileKotlinWasmJs
./gradlew :android-jvm:assembleRelease
```

## Licensing

The Kotlin bindings and JNI bridge are licensed under **GPL-2.0-or-later**
(see `LICENSE`). You must also comply with libVLC's own LGPL-2.1+ license,
the licenses of the VLC plugins you distribute, and the licenses of any
third-party codecs. The static VLC archives and embedded plugins may contain
GPL components; do not assume the whole VLC distribution is LGPL.
The `vlc` submodule is VLC's own source tree and retains its upstream
license. The static VLC archives and JNI/native artifacts that embed them add
libVLC, plugin and third-party codec binaries to the published artifacts;
comply with their LGPL/GPL licenses and ship the required notices when
redistributing those artifacts.
