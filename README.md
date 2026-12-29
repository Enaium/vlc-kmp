# vlc-kmp

Kotlin Multiplatform bindings for **libVLC 3.0.24**
(`6de05adcbaf2e8b85fe86aad4169393098628119`), with one public API across
desktop, Android and the browser.

Library version: **`1.0.2-fixed.3.0.24`**
(`<kmp-version>-fixed.<libvlc-version>`).

Native and JVM bindings use the libVLC C ABI; `js` and `wasmJs` implement the
same playback API on `HTMLMediaElement`.

## Supported platforms

| Platform | Kotlin target | Notes |
| --- | --- | --- |
| JVM | `jvm` | macOS, Linux and Windows desktop JNI |
| Android | `android` | JNI bridge, four ABI-specific AARs |
| macOS | `macosArm64`, `macosX64` | cinterop |
| Linux | `linuxX64`, `linuxArm64` | cinterop |
| Windows | `mingwX64` | cinterop |
| Android Native | `androidNativeArm64`, `androidNativeArm32`, `androidNativeX64`, `androidNativeX86` | cinterop |
| Web | `js`, `wasmJs` | `HTMLMediaElement` backend |

Not provided: Windows ARM64, Linux ARM32, iOS/tvOS.

## Artifacts

All Maven artifacts are published under `cn.enaium.vlc`.

| Artifact | Description |
| --- | --- |
| `vlc-kmp` | Common API, native/JVM/web targets |
| `vlc-kmp-jni-jvm-darwin-aarch64` | Self-contained `libvlc_jni.dylib` |
| `vlc-kmp-jni-jvm-darwin-x86_64` | Self-contained `libvlc_jni.dylib` |
| `vlc-kmp-jni-jvm-linux-x86_64` | Self-contained `libvlc_jni.so` |
| `vlc-kmp-jni-jvm-linux-aarch64` | Self-contained `libvlc_jni.so` |
| `vlc-kmp-jni-jvm-windows-x86_64` | Self-contained `vlc_jni.dll` |
| `vlc-kmp-android-jvm` | AAR with four self-contained `libvlc_jni.so` ABIs |

Desktop JVM artifacts contain one self-contained JNI shared library with
libVLC, libvlccore, plugins and static dependencies linked in. Native klibs
embed the static libVLC archive directly. No system VLC installation, plugin
path, rpath setup or runtime extraction is required.

The wasm artifact is published to npm as `@enaium/vlc-kmp`.

## Usage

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

### Android

```kotlin
implementation("cn.enaium.vlc:vlc-kmp:1.0.2-fixed.3.0.24")
```

The Android JNI AAR contains one self-contained `libvlc_jni.so` for each ABI
(`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`); no separate `libvlc.so` is
packaged. `androidNative*` klibs embed the matching static libVLC archive.

### Browser

`js` and `wasmJs` expose the same interfaces. `Vlc.create()` creates a hidden
`<video>` element; `VlcWeb.create(video)` uses an existing element:

```kotlin
val engine = VlcWeb.create(document.getElementById("video") as HTMLVideoElement)
val player = engine.createMediaPlayer()
player.media = engine.createMedia("movie.mp4")
player.play()
```

This is a browser media backend, not a libVLC-for-Wasm port. It supports the
protocols, codecs and controls available through `HTMLMediaElement`; libVLC-only
renderers, filters, snapshots, software frame callbacks and custom protocols
are reported as unsupported.

The npm package exports the browser API and includes generated JavaScript,
TypeScript declarations and package documentation.

### Capabilities

`VlcCapabilities` distinguishes the native libVLC backend from the browser
backend:

- `nativeLibVlc`: `true` on JVM, Android and Kotlin/Native; `false` on web
- `softwareVideoCallbacks`, `snapshot`, `rendererDiscovery`: backend-specific
- unsupported operations return `false` instead of silently accepting calls

## Versioning

Artifacts use `<kmp-version>-fixed.<libvlc-version>`, for example
`1.0.2-fixed.3.0.24`: `1.0.2` is this KMP module's version and `3.0.24` is the
pinned libVLC release.

## Limitations

- The web backend is limited to what `HTMLMediaElement` exposes and is not a
  libVLC WASM build.
- No Windows ARM64, Linux ARM32, iOS or tvOS targets.
- Native/JVM video output requires a host-owned sink for software frames
  (the bundled example uses SDL3 + Dear ImGui).
- No separate `libvlc.so`/`libvlccore` runtime libraries are packaged; use the
  full `vlc-kmp` artifacts rather than a bare, unlinked libVLC installation.

## License

The Kotlin bindings, JNI bridge and example player are licensed under
**LGPL-2.1-or-later**; see `LICENSE`. The `vlc` source tree retains its
upstream licenses: libVLC core is LGPL-2.1-or-later (see `vlc/COPYING.LIB`);
individual VLC modules and embedded third-party codecs retain their upstream
licenses.

Static libVLC builds in this repository are LGPL-only: contrib dependencies
are built with `--disable-gpl`, and GPL-licensed VLC modules (such as
x264/x265 encoders, logger, control interfaces and several filters/demuxers)
are excluded when the combined static archive is created. When redistributing
embedded libVLC artifacts, comply with LGPL-2.1-or-later, including its
relinking/source availability requirements, and ship the required notices.
