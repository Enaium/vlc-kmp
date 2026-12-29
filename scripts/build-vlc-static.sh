#!/usr/bin/env bash
#
# Builds a self-contained static libVLC archive from the pinned VLC submodule.
#
#   scripts/build-vlc-static.sh <target> [output-directory]
#
# The output directory contains:
#   libvlc-full-static.a  libvlc + libvlccore + compat + plugins + contrib libs
#   cmake/vlc-static.cmake
#   linker-options.txt
#
# The static module table is compiled into the archive so libVLC registers
# every plugin without loading shared objects at runtime. Only LGPL-2.1-or-
# later plugins are included; VLC's GPL modules are omitted from the archive.

set -euo pipefail

# Gradle Exec starts MSYS2 bash directly from Java on Windows; make the
# standard MSYS2 tool directories available before running any commands.
if [ "${OS:-}" = "Windows_NT" ]; then
    export MSYSTEM="${MSYSTEM:-MINGW64}"
    export PATH="/mingw64/bin:/usr/bin:/bin:$PATH"
    # Use MSYS pkgconf so POSIX contrib paths emitted by VLC's makefiles work
    # with MinGW compilers on Windows.
    export PKG_CONFIG=/usr/bin/pkg-config
fi

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "usage: $0 <macos-arm64|macos-x86_64|linux-x86_64|linux-aarch64|windows-x86_64|android-arm64|android-armv7|android-x86_64|android-x86> [output-directory]" >&2
    exit 2
fi

TARGET="$1"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT_DIR/vlc"
OUT_DIR="${2:-$ROOT_DIR/build/vlc-static/$TARGET}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
JOBS="${JOBS:-$( (sysctl -n hw.ncpu || nproc || echo 4) 2>/dev/null )}"

# A recent bison is required by VLC's webvtt grammar. Homebrew's bison is
# keg-only on macOS, so prepend it when available.
if [ -x /opt/homebrew/opt/bison/bin/bison ]; then
    export PATH="/opt/homebrew/opt/bison/bin:$PATH"
elif [ -x /usr/local/opt/bison/bin/bison ]; then
    export PATH="/usr/local/opt/bison/bin:$PATH"
fi

case "$TARGET" in
    macos-arm64)    TARGET_OS=darwin;  TARGET_ARCH=arm64;  HOST_TRIPLET=aarch64-apple-darwin ;;
    macos-x86_64)   TARGET_OS=darwin;  TARGET_ARCH=x86_64; HOST_TRIPLET=x86_64-apple-darwin ;;
    linux-x86_64)   TARGET_OS=linux;   TARGET_ARCH=x86_64; HOST_TRIPLET=x86_64-linux-gnu ;;
    linux-aarch64)  TARGET_OS=linux;   TARGET_ARCH=aarch64; HOST_TRIPLET=aarch64-linux-gnu ;;
    windows-x86_64) TARGET_OS=windows; TARGET_ARCH=x86_64; HOST_TRIPLET=x86_64-w64-mingw32 ;;
    android-arm64)  TARGET_OS=android; TARGET_ARCH=aarch64; HOST_TRIPLET=aarch64-linux-android; ANDROID_ABI=arm64-v8a; ANDROID_CLANG_PREFIX=aarch64-linux-android24 ;;
    android-armv7)  TARGET_OS=android; TARGET_ARCH=armv7a; HOST_TRIPLET=armv7a-linux-androideabi; ANDROID_ABI=armeabi-v7a; ANDROID_CLANG_PREFIX=armv7a-linux-androideabi24 ;;
    android-x86_64) TARGET_OS=android; TARGET_ARCH=x86_64; HOST_TRIPLET=x86_64-linux-android; ANDROID_ABI=x86_64; ANDROID_CLANG_PREFIX=x86_64-linux-android24 ;;
    android-x86)    TARGET_OS=android; TARGET_ARCH=x86; HOST_TRIPLET=i686-linux-android; ANDROID_ABI=x86; ANDROID_CLANG_PREFIX=i686-linux-android24 ;;
    *)
        echo "unsupported VLC static target: $TARGET" >&2
        exit 2
        ;;
esac

HOST_MACHINE="$(uname -m | sed 's/arm64/aarch64/')"
BUILD_ON_WINDOWS=0
case "$(uname -s)" in
    Darwin) BUILD_TRIPLET="${HOST_MACHINE}-apple-darwin" ;;
    Linux)  BUILD_TRIPLET="${HOST_MACHINE}-linux-gnu" ;;
    MINGW*|MSYS*|CYGWIN*)
        BUILD_ON_WINDOWS=1
        BUILD_TRIPLET="${HOST_MACHINE}-w64-mingw32"
        ;;
    *) BUILD_TRIPLET="$HOST_TRIPLET" ;;
esac
CROSS_COMPILE=0
[ "$HOST_TRIPLET" = "$BUILD_TRIPLET" ] || CROSS_COMPILE=1

if [ "$TARGET_OS" = "android" ] && [ -z "${ANDROID_NDK:-}" ]; then
    for candidate in "${ANDROID_NDK_ROOT:-}" "${ANDROID_NDK_HOME:-}" \
        "${ANDROID_HOME:-}/ndk/27.0.12077973" "${ANDROID_SDK_ROOT:-}/ndk/27.0.12077973" \
        "$HOME/Library/Android/sdk/ndk/27.0.12077973"; do
        if [ -n "$candidate" ] && [ -d "$candidate" ]; then
            ANDROID_NDK="$candidate"
            break
        fi
    done
    if [ -z "${ANDROID_NDK:-}" ] && [ -d "$HOME/Library/Android/sdk/ndk" ]; then
        ANDROID_NDK="$(ls -d "$HOME/Library/Android/sdk/ndk"/* 2>/dev/null | sort | tail -1)"
    fi
    if [ -z "${ANDROID_NDK:-}" ] || [ ! -d "$ANDROID_NDK" ]; then
        echo "Android NDK not found; set ANDROID_NDK" >&2
        exit 2
    fi
fi
if [ "$TARGET_OS" = "android" ]; then
    case "$(uname -s)" in
        Darwin) NDK_HOST_TAG=darwin-x86_64 ;;
        Linux) NDK_HOST_TAG=linux-x86_64 ;;
        MINGW*|MSYS*|CYGWIN*) NDK_HOST_TAG=windows-x86_64 ;;
        *) echo "Unsupported NDK host platform" >&2; exit 2 ;;
    esac
    NDK_TOOLCHAIN="$ANDROID_NDK/toolchains/llvm/prebuilt/$NDK_HOST_TAG"
    ANDROID_API="${VLC_STATIC_ANDROID_API:-24}"
    export ANDROID_NDK ANDROID_ABI ANDROID_API
    CC="${VLC_STATIC_CC:-$NDK_TOOLCHAIN/bin/${ANDROID_CLANG_PREFIX}-clang}"
    CXX="${VLC_STATIC_CXX:-$NDK_TOOLCHAIN/bin/${ANDROID_CLANG_PREFIX}-clang++}"
    OBJC="${VLC_STATIC_OBJC:-$CC}"
    AR="${VLC_STATIC_AR:-$NDK_TOOLCHAIN/bin/llvm-ar}"
    RANLIB="${VLC_STATIC_RANLIB:-$NDK_TOOLCHAIN/bin/llvm-ranlib}"
    NM="${VLC_STATIC_NM:-$NDK_TOOLCHAIN/bin/llvm-nm}"
    STRIP="${VLC_STATIC_STRIP:-$NDK_TOOLCHAIN/bin/llvm-strip}"
    LD="${VLC_STATIC_LD:-$NDK_TOOLCHAIN/bin/ld.lld}"
else
    COMMON_PREFIX=""
    case "$TARGET" in
        macos-*)
            DEFAULT_CC=/usr/bin/clang
            DEFAULT_CXX=/usr/bin/clang++
            DEFAULT_OBJC=/usr/bin/clang
            COMMON_PREFIX=/usr/bin/
            ;;
        linux-x86_64)
            if [ "$HOST_MACHINE" = "x86_64" ] && uname -s | grep -qi linux; then
                DEFAULT_CC=gcc; DEFAULT_CXX=g++
            else
                DEFAULT_CC=x86_64-linux-gnu-gcc; DEFAULT_CXX=x86_64-linux-gnu-g++
                COMMON_PREFIX=x86_64-linux-gnu-
            fi
            ;;
        linux-aarch64)
            if [ "$HOST_MACHINE" = "aarch64" ] && uname -s | grep -qi linux; then
                DEFAULT_CC=gcc; DEFAULT_CXX=g++
            else
                DEFAULT_CC=aarch64-linux-gnu-gcc; DEFAULT_CXX=aarch64-linux-gnu-g++
                COMMON_PREFIX=aarch64-linux-gnu-
            fi
            ;;
        windows-x86_64)
            case "$(uname -s)" in
                MINGW*|MSYS*|CYGWIN*)
                    DEFAULT_CC=gcc; DEFAULT_CXX=g++; COMMON_PREFIX=
                    ;;
                *)
                    DEFAULT_CC=x86_64-w64-mingw32-gcc; DEFAULT_CXX=x86_64-w64-mingw32-g++
                    COMMON_PREFIX=x86_64-w64-mingw32-
                    ;;
            esac
            ;;
    esac
    CC="${VLC_STATIC_CC:-$DEFAULT_CC}"
    CXX="${VLC_STATIC_CXX:-$DEFAULT_CXX}"
    OBJC="${VLC_STATIC_OBJC:-${DEFAULT_OBJC:-$CC}}"
    AR="${VLC_STATIC_AR:-${COMMON_PREFIX}ar}"
    RANLIB="${VLC_STATIC_RANLIB:-${COMMON_PREFIX}ranlib}"
    NM="${VLC_STATIC_NM:-${COMMON_PREFIX}nm}"
    STRIP="${VLC_STATIC_STRIP:-${COMMON_PREFIX}strip}"
    LD="${VLC_STATIC_LD:-${COMMON_PREFIX}ld}"
fi

COMMON_CFLAGS="-O2"
COMMON_LDFLAGS=""
if [ "$TARGET_OS" = "darwin" ]; then
    SDK_ROOT="$(xcrun --sdk macosx --show-sdk-path)"
    MACHO_ARCH="$TARGET_ARCH"
    COMMON_CFLAGS="-arch $MACHO_ARCH -isysroot $SDK_ROOT -mmacosx-version-min=12.0 -O2"
    COMMON_LDFLAGS="-arch $MACHO_ARCH -mmacosx-version-min=12.0"
elif [ "$TARGET_OS" = "android" ]; then
    COMMON_CFLAGS="-O2 -fPIC"
    COMMON_LDFLAGS=""
elif [ "$TARGET_OS" = "linux" ] && [ "$TARGET_ARCH" = "aarch64" ]; then
    # GCC 9+ outline atomics helpers are absent from Kotlin/Native's GCC 8
    # Linux sysroot. PIC is required when the archive is linked into libvlc_jni.so.
    COMMON_CFLAGS="-O2 -fPIC -mno-outline-atomics"
elif [ "$TARGET_OS" = "linux" ]; then
    COMMON_CFLAGS="-O2 -fPIC"
elif [ "$TARGET_OS" = "windows" ]; then
    COMMON_LDFLAGS="-static-libgcc -static-libstdc++"
fi
CFLAGS="${VLC_STATIC_CFLAGS:-$COMMON_CFLAGS}"
if [ "$TARGET_OS" = "windows" ] && [ -z "${VLC_STATIC_CFLAGS:-}" ]; then
    # GCC 16 defaults to C23, where VLC 3's ATOMIC_VAR_INIT use was removed.
    CFLAGS="$CFLAGS -std=gnu11"
fi
CXXFLAGS="${VLC_STATIC_CXXFLAGS:-$COMMON_CFLAGS}"
OBJCFLAGS="${VLC_STATIC_OBJCFLAGS:-$COMMON_CFLAGS}"
CPPFLAGS="${VLC_STATIC_CPPFLAGS:-}"
LDFLAGS="${VLC_STATIC_LDFLAGS:-$COMMON_LDFLAGS}"

CONTRIB_BUILD="$OUT_DIR/contrib-build"
CONTRIB_PREFIX="$OUT_DIR/contrib"
VLC_BUILD="$OUT_DIR/vlc-build"
VLC_PREFIX="$OUT_DIR/vlc-prefix"
ARCHIVE="$OUT_DIR/libvlc-full-static.a"
ARCHIVE_FORMAT="lgpl-2.1-plugins-v2"
ARCHIVE_STAMP="$OUT_DIR/.archive-format"
CONFIG_CMAKE="$OUT_DIR/cmake/vlc-static.cmake"
LINK_FLAGS="$OUT_DIR/linker-options.txt"

if [ -f "$ARCHIVE" ] && [ -f "$LINK_FLAGS" ] && [ -f "$CONFIG_CMAKE" ] \
    && [ "$(cat "$ARCHIVE_STAMP" 2>/dev/null || true)" = "$ARCHIVE_FORMAT" ] \
    && [ "${VLC_STATIC_FORCE:-0}" != "1" ]; then
    echo "VLC static archive is up to date: $ARCHIVE"
    exit 0
fi

mkdir -p "$OUT_DIR" "$CONTRIB_BUILD" "$CONTRIB_PREFIX" "$VLC_BUILD" "$VLC_PREFIX" "$OUT_DIR/cmake"

if [ "$TARGET_OS" = "windows" ] && ! command -v pkg-config >/dev/null 2>&1 \
    && command -v pkgconf >/dev/null 2>&1; then
    export PKG_CONFIG=pkgconf
fi

# ---------------------------------------------------------------------------
# Bootstrap VLC source (generates configure/Makefiles)
# ---------------------------------------------------------------------------
if [ ! -f "$SRC_DIR/configure" ]; then
    echo "Bootstrapping VLC source..."
    (cd "$SRC_DIR" && ./bootstrap)
fi

# ---------------------------------------------------------------------------
# Build static contrib dependencies (ffmpeg and friends)
# ---------------------------------------------------------------------------
write_contrib_config() {
    cat > "$CONTRIB_BUILD/config.mak" <<EOF
CC := $CC
CXX := $CXX
OBJC := $OBJC
CPPFLAGS := $CPPFLAGS
CFLAGS := $CFLAGS
CXXFLAGS := $CXXFLAGS
OBJCFLAGS := $OBJCFLAGS
LDFLAGS := $LDFLAGS
AR := $AR
RANLIB := $RANLIB
NM := $NM
STRIP := $STRIP
LD := $LD
EOF
}

write_contrib_config
if [ ! -f "$OUT_DIR/.contrib-built" ]; then
    echo "Building static VLC contrib dependencies for $TARGET..."
    (
        cd "$CONTRIB_BUILD"
        export PATH
        export PKG_CONFIG_LIBDIR=/nonexistent
        export PKG_CONFIG_PATH="$CONTRIB_PREFIX/lib/pkgconfig"
        [ "$TARGET_OS" = "android" ] && export ANDROID_NDK ANDROID_ABI ANDROID_API
        CONTRIB_PKGS="ffmpeg fribidi libplacebo"
        CONTRIB_ARGS=(
            --host="$HOST_TRIPLET"
            --build="$BUILD_TRIPLET"
            --prefix="$CONTRIB_PREFIX"
            --disable-all
            --enable-ffmpeg
            --enable-fribidi
            --enable-libplacebo
        )
        if [ "$TARGET_OS" != "windows" ]; then
            # soxr's tarball contains a symlink that MSYS2 tar cannot extract
            # without Windows developer mode; it is optional for VLC playback.
            # libxml2 is skipped on Windows because its stat64 dependency is
            # absent from Kotlin/Native's older MinGW sysroot.
            CONTRIB_PKGS="$CONTRIB_PKGS libxml2 soxr"
            CONTRIB_ARGS+=(--enable-libxml2 --enable-soxr)
        fi
        CONTRIB_ARGS+=(--disable-gpl --disable-sout)
        "$SRC_DIR/contrib/bootstrap" "${CONTRIB_ARGS[@]}"
        # Avoid picking up host liblzma headers/libs in libxml2's CMake checks
        # on runners that happen to have liblzma-dev installed.
        if [ -f "$CONTRIB_BUILD/toolchain.cmake" ]; then
            printf '\nset(CMAKE_DISABLE_FIND_PACKAGE_LibLZMA ON CACHE BOOL "" FORCE)\n' \
                >> "$CONTRIB_BUILD/toolchain.cmake"
        fi
        # FFmpeg's configure enables liblzma when headers exist on the build
        # host; disable it so the static archive never depends on host lzma.
        if [ -f "$CONTRIB_BUILD/Makefile" ]; then
            printf '\nFFMPEGCONF += --disable-lzma\n' >> "$CONTRIB_BUILD/Makefile"
        fi
        # Keep the include-time PKGS scan from pulling x86_64 AMF headers.
        # libplacebo's rule invokes bare `make`; build it without a jobserver
        # first so GNU make 4.3+ does not close inherited jobserver pipes.
        make -j1 "PKGS=$CONTRIB_PKGS" .libplacebo
        make -j"$JOBS" "PKGS=$CONTRIB_PKGS"
    ) > "$OUT_DIR/contrib-build.log" 2>&1 || {
        echo "contrib build failed; see $OUT_DIR/contrib-build.log" >&2
        tail -60 "$OUT_DIR/contrib-build.log" >&2
        exit 1
    }
    touch "$OUT_DIR/.contrib-built"
fi

# ---------------------------------------------------------------------------
# Configure and build VLC itself as static libraries and static plugins
# ---------------------------------------------------------------------------
COMMON_CONFIGURE=(
    --prefix="$VLC_PREFIX"
    --with-contrib="$CONTRIB_PREFIX"
    --disable-shared --enable-static --disable-vlc
    --disable-sse --disable-mmx
    --disable-a52 --disable-vcd --disable-libcddb
    --disable-macosx --disable-macosx-avfoundation
    --disable-lua --disable-qt --disable-skins2 --disable-vlm
    --disable-nls --disable-notify --disable-projectm --disable-goom
    --disable-dvdread --disable-dvdnav --disable-bluray
    --disable-linsys --disable-libva --disable-gme --disable-tremor
    --disable-fluidsynth --disable-jack --disable-pulse --disable-mtp
    --disable-screen --disable-sparkle --disable-addonmanagermodules --disable-mad
)
case "$TARGET_OS" in
    linux|android)
        COMMON_CONFIGURE+=(
            --disable-xcb --disable-wayland --disable-xvideo --disable-sdl
            --disable-alsa --disable-oss --disable-dbus --disable-v4l2
            --disable-dc1394 --disable-dv1394 --disable-vdpau
        )
        ;;
    windows)
        COMMON_CONFIGURE+=(
            --disable-d3d9 --disable-d3d11 --disable-dxva2 --disable-direct3d
            --disable-libxml2
        )
        ;;
esac

if [ -f "$VLC_PREFIX/lib/libvlc.a" ] && [ -f "$VLC_PREFIX/lib/vlc/libcompat.a" ] \
    && [ "${VLC_STATIC_FORCE:-0}" != "1" ]; then
    echo "Reusing existing static VLC build: $VLC_PREFIX"
else
    echo "Configuring static VLC for $TARGET..."
    (
        cd "$VLC_BUILD"
        export CC CXX OBJC CPPFLAGS CFLAGS CXXFLAGS OBJCFLAGS LDFLAGS AR RANLIB NM STRIP LD
        export PATH
        export PKG_CONFIG_LIBDIR=/nonexistent
        export PKG_CONFIG_PATH="$CONTRIB_PREFIX/lib/pkgconfig"
        if [ "$TARGET_OS" = "android" ]; then
            export ANDROID_NDK ANDROID_ABI ANDROID_API
            export ac_cv_header_sys_shm_h=no
            export ac_cv_header_sys_ipc_h=no
        fi
        if [ "$TARGET_OS" = "windows" ]; then
            # Build VLC's own tdestroy fallback; K/N's older MinGW runtime
            # does not export tdestroy from msvcrt/libmingwex.
            export ac_cv_func_tdestroy=no
            # MSYS2's iconv import library is not part of Kotlin/Native's
            # MinGW sysroot (or the JNI link line); use VLC's fallback paths.
            export am_cv_func_iconv=no
            export am_cv_lib_iconv=no
        fi
        if [ "$TARGET_OS" = "windows" ] && [ "$BUILD_ON_WINDOWS" = 1 ]; then
            export BUILDCC="${BUILDCC:-$CC}"
        fi
        "$SRC_DIR/configure" \
            --host="$HOST_TRIPLET" --build="$BUILD_TRIPLET" \
            "${COMMON_CONFIGURE[@]}"
    ) > "$OUT_DIR/vlc-configure.log" 2>&1 || {
        echo "VLC configure failed; see $OUT_DIR/vlc-configure.log" >&2
        tail -60 "$OUT_DIR/vlc-configure.log" >&2
        exit 1
    }

    echo "Building static VLC for $TARGET..."
    (
        cd "$VLC_BUILD"
        export CC CXX OBJC CPPFLAGS CFLAGS CXXFLAGS OBJCFLAGS LDFLAGS AR RANLIB NM STRIP LD
        export PATH
        make -j"$JOBS"
        make install
    ) > "$OUT_DIR/vlc-build.log" 2>&1 || {
        echo "VLC static build failed; see $OUT_DIR/vlc-build.log" >&2
        tail -80 "$OUT_DIR/vlc-build.log" >&2
        exit 1
    }
fi

# ---------------------------------------------------------------------------
# Static module table and combined archive
# ---------------------------------------------------------------------------
# Keep the same optional-module pruning as VLC's official fullstatic Apple
# build: avoids duplicate symbols from utility filter modules and keeps the
# archive reasonably sized. Everything needed for libVLC playback remains.
REMOVED_MODULES="
stats stats_stream_out shm rc hotkeys gestures dynamicoverlay rss ball
magnify audiobargraph_v audiobargraph_a clone mosaic stream_out_mosaic_bridge
puzzle t140 ripple motiondetect motionblur sharpen grain posterize mirror wall
scene blendbench psychedelic alphamask audioscrobbler export smf podcast
bluescreen erase speex_resampler gradient visual invert sepia wave hqdn3d
headphone_channel_mixer gaussianblur gradfun extract colorthres antiflicker
anaglyph remap oldmovie vhs demuxdump fingerprinter access_output_udp
access_output_livehttp
"
if [ "$TARGET_OS" = "windows" ] || [ "$TARGET_OS" = "linux" ]; then
    # VLC's C++ adaptive streaming plugin references libstdc++ symbols newer
    # than the GCC runtime shipped in Kotlin/Native's native sysroots.
    REMOVED_MODULES="$REMOVED_MODULES adaptive"
fi
if [ "$TARGET_OS" = "windows" ]; then
    # DirectShow capture uses C++ std::deque symbols missing from K/N's older
    # MinGW libstdc++; capture hardware is not a portable playback requirement.
    REMOVED_MODULES="$REMOVED_MODULES dshow"
fi
REMOVED_MODULES="$(printf '%s' "$REMOVED_MODULES" | tr '\n' ' ')"

PLUGIN_DIR="$VLC_PREFIX/lib/vlc/plugins"
if [ ! -d "$PLUGIN_DIR" ]; then
    echo "missing static plugin directory: $PLUGIN_DIR" >&2
    exit 1
fi

STATIC_C="$OUT_DIR/static-module-list.c"
LIST_FILE="$OUT_DIR/static-libs.list"
: > "$LIST_FILE"
{
    echo '#include <stddef.h>'
    if [ "$TARGET_OS" = "linux" ]; then
        cat <<'EOF'
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wchar.h>

/*
 * glibc 2.38+ redirects C23 integer/scan parsing to __isoc23_* when
 * _GNU_SOURCE is enabled. Older glibc runtimes, including the sysroot
 * Kotlin/Native links against, only provide the classic entry points.
 * VLC does not rely on binary %b/0b extensions, so forwarding is equivalent.
 */
__attribute__((weak)) long __isoc23_strtol(const char *nptr, char **endptr, int base) {
    return strtol(nptr, endptr, base);
}
__attribute__((weak)) unsigned long __isoc23_strtoul(const char *nptr, char **endptr, int base) {
    return strtoul(nptr, endptr, base);
}
__attribute__((weak)) long long __isoc23_strtoll(const char *nptr, char **endptr, int base) {
    return strtoll(nptr, endptr, base);
}
__attribute__((weak)) unsigned long long __isoc23_strtoull(const char *nptr, char **endptr, int base) {
    return strtoull(nptr, endptr, base);
}
__attribute__((weak)) intmax_t __isoc23_strtoimax(const char *nptr, char **endptr, int base) {
    return strtoimax(nptr, endptr, base);
}
__attribute__((weak)) uintmax_t __isoc23_strtoumax(const char *nptr, char **endptr, int base) {
    return strtoumax(nptr, endptr, base);
}
__attribute__((weak)) long __isoc23_wcstol(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstol(nptr, endptr, base);
}
__attribute__((weak)) unsigned long __isoc23_wcstoul(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstoul(nptr, endptr, base);
}
__attribute__((weak)) long long __isoc23_wcstoll(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstoll(nptr, endptr, base);
}
__attribute__((weak)) unsigned long long __isoc23_wcstoull(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstoull(nptr, endptr, base);
}
__attribute__((weak)) intmax_t __isoc23_wcstoimax(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstoimax(nptr, endptr, base);
}
__attribute__((weak)) uintmax_t __isoc23_wcstoumax(const wchar_t *nptr, wchar_t **endptr, int base) {
    return wcstoumax(nptr, endptr, base);
}
__attribute__((weak)) int __isoc23_scanf(const char *format, ...) {
    va_list ap;
    va_start(ap, format);
    int result = vscanf(format, ap);
    va_end(ap);
    return result;
}
__attribute__((weak)) int __isoc23_fscanf(FILE *stream, const char *format, ...) {
    va_list ap;
    va_start(ap, format);
    int result = vfscanf(stream, format, ap);
    va_end(ap);
    return result;
}
__attribute__((weak)) int __isoc23_sscanf(const char *string, const char *format, ...) {
    va_list ap;
    va_start(ap, format);
    int result = vsscanf(string, format, ap);
    va_end(ap);
    return result;
}
__attribute__((weak)) int __isoc23_vscanf(const char *format, va_list ap) {
    return vscanf(format, ap);
}
__attribute__((weak)) int __isoc23_vfscanf(FILE *stream, const char *format, va_list ap) {
    return vfscanf(stream, format, ap);
}
__attribute__((weak)) int __isoc23_vsscanf(const char *string, const char *format, va_list ap) {
    return vsscanf(string, format, ap);
}
__attribute__((weak)) int fcntl64(int fd, int cmd, ...) {
    va_list ap;
    va_start(ap, cmd);
    long arg = va_arg(ap, long);
    va_end(ap);
    return fcntl(fd, cmd, arg);
}
__attribute__((weak)) size_t strlcpy(char *dst, const char *src, size_t size) {
    size_t length = strlen(src);
    if (size != 0) {
        size_t copy = length >= size ? size - 1 : length;
        memcpy(dst, src, copy);
        dst[copy] = '\0';
    }
    return length;
}
__attribute__((weak)) size_t strlcat(char *dst, const char *src, size_t size) {
    size_t dlen = 0;
    while (dlen < size && dst[dlen] != '\0') {
        dlen++;
    }
    size_t slen = strlen(src);
    if (dlen == size) {
        return size + slen;
    }
    size_t copy = size - dlen - 1;
    if (slen < copy) {
        copy = slen;
    }
    memcpy(dst + dlen, src, copy);
    dst[dlen + copy] = '\0';
    return dlen + slen;
}
__attribute__((weak)) int getentropy(void *buffer, size_t length) {
    if (length > 256) {
        errno = EIO;
        return -1;
    }
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        return -1;
    }
    unsigned char *bytes = (unsigned char *)buffer;
    size_t done = 0;
    while (done < length) {
        ssize_t n = read(fd, bytes + done, length - done);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            close(fd);
            return -1;
        }
        if (n == 0) {
            close(fd);
            errno = EIO;
            return -1;
        }
        done += (size_t)n;
    }
    close(fd);
    return 0;
}
EOF
    fi
    if [ "$TARGET_OS" = "windows" ]; then
        cat <<'EOF'
/*
 * MinGW headers compile VLC's Windows error table and older modules against
 * MSVCRT data imports. Kotlin/Native's bundled MinGW import libraries lack
 * these symbols; provide local tables so the archive links standalone.
 */
static int vlc_compat_sys_nerr = 0;
static const char *const vlc_compat_sys_errlist[] = { NULL };
int *__imp___sys_nerr = &vlc_compat_sys_nerr;
const char *const *__imp___sys_errlist = vlc_compat_sys_errlist;

/*
 * Newer MSYS2 MinGW headers declare _getc_nolock/_putc_nolock/_set_errno as
 * MSVCRT dllimports while Kotlin/Native's older sysroot only exports plain
 * functions from libmingwex; the linker rejects the import references even
 * though the implementations exist. Same for strndup, which MSYS2 detects
 * during configure but the K/N sysroot lacks. Provide local wrappers and
 * the expected import pointers so both JNI and Kotlin/Native link cleanly.
 */
extern void *malloc(size_t);
extern void *memcpy(void *, const void *, size_t);
extern int fgetc(void *);
extern int fputc(int, void *);
extern int *_errno(void);

char *strndup(const char *src, size_t limit) {
    size_t length = 0;
    while (length < limit && src[length] != '\0') {
        length++;
    }
    char *copy = (char *)malloc(length + 1);
    if (copy == NULL) {
        return NULL;
    }
    memcpy(copy, src, length);
    copy[length] = '\0';
    return copy;
}

int _getc_nolock(void *stream) {
    return fgetc(stream);
}

int _putc_nolock(int c, void *stream) {
    return fputc(c, stream);
}

int _set_errno(int value) {
    int *current = _errno();
    if (current != NULL) {
        *current = value;
    }
    return 0;
}

int (*__imp__getc_nolock)(void *) = _getc_nolock;
int (*__imp__putc_nolock)(int, void *) = _putc_nolock;
int (*__imp__set_errno)(int) = _set_errno;

/*
 * Current MSYS2 MinGW headers import atoll from the CRT, while Kotlin/Native's
 * older sysroot only provides the plain libmingwex symbol. Keep an import
 * pointer with a self-contained decimal parser so VLC objects link cleanly.
 */
static long long vlc_compat_atoll(const char *text) {
    long long value = 0;
    int negative = 0;
    while (*text == ' ' || *text == '\t' || *text == '\n'
        || *text == '\r' || *text == '\v' || *text == '\f') {
        text++;
    }
    if (*text == '+' || *text == '-') {
        negative = (*text == '-');
        text++;
    }
    while (*text >= '0' && *text <= '9') {
        value = value * 10 + (*text - '0');
        text++;
    }
    return negative ? -value : value;
}
long long (*__imp_atoll)(const char *) = vlc_compat_atoll;

/*
 * Newer VLC contrib winpthread headers route timed calls through the
 * *64 time entry points, but Kotlin/Native's bundled winpthread library only
 * exports the unsuffixed 64-bit time_t variants. On x86_64 Windows their
 * timespec layouts match, so direct forwarding is sufficient.
 */
extern int clock_gettime(int, void *);
extern int clock_settime(int, const void *);
extern int clock_getres(int, void *);
extern int clock_nanosleep(int, int, const void *, void *);
extern int nanosleep(const void *, void *);
extern int pthread_cond_timedwait(void *, void *, const void *);
extern int pthread_cond_timedwait_relative_np(void *, void *, const void *);
extern int pthread_mutex_timedlock(void *, const void *);
extern int pthread_rwlock_timedrdlock(void *, const void *);
extern int pthread_rwlock_timedwrlock(void *, const void *);

int clock_gettime64(int clockid, void *tp) {
    return clock_gettime(clockid, tp);
}
int clock_settime64(int clockid, const void *tp) {
    return clock_settime(clockid, tp);
}
int clock_getres64(int clockid, void *res) {
    return clock_getres(clockid, res);
}
int clock_nanosleep64(int clockid, int flags, const void *request, void *remain) {
    return clock_nanosleep(clockid, flags, request, remain);
}
int nanosleep64(const void *request, void *remain) {
    return nanosleep(request, remain);
}
int pthread_cond_timedwait64(void *cond, void *mutex, const void *abstime) {
    return pthread_cond_timedwait(cond, mutex, abstime);
}
int pthread_cond_timedwait64_relative_np(void *cond, void *mutex, const void *abstime) {
    return pthread_cond_timedwait_relative_np(cond, mutex, abstime);
}
int pthread_mutex_timedlock64(void *mutex, const void *abstime) {
    return pthread_mutex_timedlock(mutex, abstime);
}
int pthread_rwlock_timedrdlock64(void *rwlock, const void *abstime) {
    return pthread_rwlock_timedrdlock(rwlock, abstime);
}
int pthread_rwlock_timedwrlock64(void *rwlock, const void *abstime) {
    return pthread_rwlock_timedwrlock(rwlock, abstime);
}
/* C11 timespec_get maps to the UCRT _timespec64_get entry point. */
int _timespec64_get(void *ts, int base) {
    if (base != 1) {
        return 0;
    }
    return clock_gettime(0, ts) == 0 ? base : 0;
}
EOF
    fi
    if [ "$TARGET_OS" = "linux" ] && [ "$TARGET_ARCH" = "x86_64" ]; then
        cat <<'EOF'
#include <stdint.h>
/*
 * GCC 13 can emit __extendhfdf2 for FFmpeg's _Float16 helper when AVX512/F16C
 * detection differs from the Kotlin/Native GCC 8 sysroot. Provide a weak
 * software implementation so K/N test executables link against the archive.
 */
__attribute__((weak)) double __extendhfdf2(_Float16 value) {
    uint16_t h;
    memcpy(&h, &value, sizeof(h));
    uint64_t sign = ((uint64_t)(h & 0x8000u)) << 48;
    uint32_t exp = (h >> 10) & 0x1fu;
    uint32_t mant = h & 0x3ffu;
    uint64_t bits;
    if (exp == 0) {
        if (mant == 0) {
            bits = sign;
        } else {
            int e = -14;
            while ((mant & 0x400u) == 0) {
                mant <<= 1;
                --e;
            }
            mant &= 0x3ffu;
            bits = sign | ((uint64_t)(e + 1023) << 52) | ((uint64_t)mant << 42);
        }
    } else if (exp == 31) {
        bits = sign | 0x7ff0000000000000ULL | ((uint64_t)mant << 42);
    } else {
        bits = sign | ((uint64_t)(exp - 15 + 1023) << 52) | ((uint64_t)mant << 42);
    }
    double result;
    memcpy(&result, &bits, sizeof(bits));
    return result;
}
EOF
    fi
    if [ "$TARGET_OS" = "linux" ] && [ "$TARGET_ARCH" = "aarch64" ]; then
        cat <<'EOF'
/*
 * Weak ARMv8 outline-atomic helpers. Kotlin/Native's Linux arm64 sysroot
 * has GCC 8 libgcc, which lacks these GCC 9+ helpers; prebuilt static
 * libraries compiled with a newer compiler can otherwise fail to link.
 * This file is compiled with -mno-outline-atomics, so the builtins inline
 * instructions and do not recurse into these helpers.
 */
#define VLC_CAS(SIZE, TYPE) \
__attribute__((weak)) TYPE __aarch64_cas##SIZE##_relax(TYPE oldv, TYPE newv, volatile void *ptr) { \
    __atomic_compare_exchange_n((volatile TYPE *)ptr, &oldv, newv, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED); \
    return oldv; \
} \
__attribute__((weak)) TYPE __aarch64_cas##SIZE##_acq_rel(TYPE oldv, TYPE newv, volatile void *ptr) { \
    __atomic_compare_exchange_n((volatile TYPE *)ptr, &oldv, newv, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE); \
    return oldv; \
} \
__attribute__((weak)) TYPE __aarch64_cas##SIZE##_sync(TYPE oldv, TYPE newv, volatile void *ptr) { \
    __atomic_compare_exchange_n((volatile TYPE *)ptr, &oldv, newv, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); \
    return oldv; \
}
#define VLC_LDADD(SIZE, TYPE) \
__attribute__((weak)) TYPE __aarch64_ldadd##SIZE##_relax(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_add((volatile TYPE *)ptr, value, __ATOMIC_RELAXED); \
} \
__attribute__((weak)) TYPE __aarch64_ldadd##SIZE##_acq_rel(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_add((volatile TYPE *)ptr, value, __ATOMIC_ACQ_REL); \
} \
__attribute__((weak)) TYPE __aarch64_ldadd##SIZE##_sync(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_add((volatile TYPE *)ptr, value, __ATOMIC_SEQ_CST); \
}
#define VLC_LDSET(SIZE, TYPE) \
__attribute__((weak)) TYPE __aarch64_ldset##SIZE##_relax(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_or((volatile TYPE *)ptr, value, __ATOMIC_RELAXED); \
} \
__attribute__((weak)) TYPE __aarch64_ldset##SIZE##_acq_rel(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_or((volatile TYPE *)ptr, value, __ATOMIC_ACQ_REL); \
} \
__attribute__((weak)) TYPE __aarch64_ldset##SIZE##_sync(TYPE value, volatile void *ptr) { \
    return __atomic_fetch_or((volatile TYPE *)ptr, value, __ATOMIC_SEQ_CST); \
}
#define VLC_SWP(SIZE, TYPE) \
__attribute__((weak)) TYPE __aarch64_swp##SIZE##_relax(TYPE value, volatile void *ptr) { \
    return __atomic_exchange_n((volatile TYPE *)ptr, value, __ATOMIC_RELAXED); \
} \
__attribute__((weak)) TYPE __aarch64_swp##SIZE##_acq_rel(TYPE value, volatile void *ptr) { \
    return __atomic_exchange_n((volatile TYPE *)ptr, value, __ATOMIC_ACQ_REL); \
} \
__attribute__((weak)) TYPE __aarch64_swp##SIZE##_sync(TYPE value, volatile void *ptr) { \
    return __atomic_exchange_n((volatile TYPE *)ptr, value, __ATOMIC_SEQ_CST); \
}
VLC_CAS(1, unsigned char)
VLC_CAS(2, unsigned short)
VLC_CAS(4, unsigned int)
VLC_CAS(8, unsigned long long)
VLC_LDADD(1, unsigned char)
VLC_LDADD(2, unsigned short)
VLC_LDADD(4, unsigned int)
VLC_LDADD(8, unsigned long long)
VLC_LDSET(1, unsigned char)
VLC_LDSET(2, unsigned short)
VLC_LDSET(4, unsigned int)
VLC_LDSET(8, unsigned long long)
VLC_SWP(1, unsigned char)
VLC_SWP(2, unsigned short)
VLC_SWP(4, unsigned int)
VLC_SWP(8, unsigned long long)
EOF
    fi
} > "$STATIC_C"

PLUGIN_SYMBOLS=()
SKIPPED_NON_LGPL=""
while IFS= read -r -d '' plugin; do
    base="$(basename "$plugin" .a)"
    module="${base#lib}"
    module="${module%_plugin}"
    case " $REMOVED_MODULES " in
        *" $module "*) continue ;;
    esac

    # Every VLC plugin exports its license string through VLC_META_EXPORT.
    # Keep the combined static archive LGPL-2.1-or-later by including only
    # plugins that explicitly declare the LGPL license. This drops GPL-2.0-
    # or-later modules such as x264/x265 encoders, logger, control and filters.
    if ! LC_ALL=C grep -aqF 'GNU Lesser General Public License, version 2.1 or later' "$plugin"; then
        SKIPPED_NON_LGPL="$SKIPPED_NON_LGPL $module"
        continue
    fi

    symbol=""
    # Darwin's nm prefixes C symbols with '_'; ELF and PE-COFF do not.
    raw_symbol="$("$NM" -g "$plugin" 2>/dev/null | awk '$2 == "T" && $3 ~ /^_?vlc_entry__/ { print $3; exit }' || true)"
    if [ -n "$raw_symbol" ]; then
        if [ "$TARGET_OS" = "darwin" ]; then
            symbol="${raw_symbol#_}"
        else
            symbol="$raw_symbol"
        fi
    fi
    if [ -z "$symbol" ]; then
        echo "warning: no static plugin entry in $plugin" >&2
        continue
    fi
    printf '%s\n' "$plugin" >> "$LIST_FILE"
    printf 'int %s(int (*)(void *, void *, int, ...), void *);\n' "$symbol" >> "$STATIC_C"
    PLUGIN_SYMBOLS+=("$symbol")
done < <(find "$PLUGIN_DIR" -name '*.a' -type f -print0 | sort -z)

if [ -n "$SKIPPED_NON_LGPL" ]; then
    echo "Excluded non-LGPL VLC plugins:$SKIPPED_NON_LGPL" >&2
fi

if [ "${#PLUGIN_SYMBOLS[@]}" -eq 0 ]; then
    echo "no static VLC plugins found in $PLUGIN_DIR" >&2
    exit 1
fi

{
    echo 'const void *vlc_static_modules[] = {'
    for symbol in "${PLUGIN_SYMBOLS[@]}"; do
        printf '    %s,\n' "$symbol"
    done
    echo '    NULL'
    echo '};'
} >> "$STATIC_C"

# Compile the module table for the target toolchain.
MODULE_OBJ="$OUT_DIR/static-module-list.o"
    "$CC" $CPPFLAGS $CFLAGS -std=gnu11 -U_GNU_SOURCE -c "$STATIC_C" -o "$MODULE_OBJ"

printf '%s\n' \
    "$VLC_PREFIX/lib/libvlccore.a" \
    "$VLC_PREFIX/lib/libvlc.a" \
    "$VLC_PREFIX/lib/vlc/libcompat.a" >> "$LIST_FILE"
find "$CONTRIB_PREFIX/lib" -maxdepth 1 -name '*.a' -type f | sort | while IFS= read -r lib; do
    if [ "$TARGET_OS" = "windows" ]; then
        case "$lib" in
            *pthread*) continue ;;
        esac
    fi
    printf '%s\n' "$lib"
done >> "$LIST_FILE"
printf '%s\n' "$MODULE_OBJ" >> "$LIST_FILE"

rm -f "$ARCHIVE"
if [ "$TARGET_OS" = "darwin" ]; then
    /usr/bin/libtool -static -no_warning_for_no_symbols \
        -filelist "$LIST_FILE" -o "$ARCHIVE"
else
    MRI="$OUT_DIR/ar.mri"
    AR_PATH() {
        if [ "$TARGET_OS" = "windows" ] && [ "$BUILD_ON_WINDOWS" = 1 ]; then
            cygpath -m "$1"
        else
            printf '%s' "$1"
        fi
    }
    {
        echo "create $(AR_PATH "$ARCHIVE")"
        while IFS= read -r lib; do
            case "$lib" in
                *.o) echo "addmod $(AR_PATH "$lib")" ;;
                *) echo "addlib $(AR_PATH "$lib")" ;;
            esac
        done < "$LIST_FILE"
        echo "save"
        echo "end"
    } > "$MRI"
    "$AR" -M < "$MRI"
fi

# ---------------------------------------------------------------------------
# Link metadata consumed by the JNI CMake build and cinterop definitions
# ---------------------------------------------------------------------------
if [ "$TARGET_OS" = "darwin" ]; then
    FRAMEWORKS=(
        AVFoundation Accelerate AddressBook AppKit ApplicationServices
        AudioToolbox AudioUnit CFNetwork Cocoa CoreAudio CoreFoundation
        CoreGraphics CoreImage CoreMedia CoreServices CoreText CoreVideo
        DiskArbitration Foundation IOKit IOSurface MediaPlayer OpenGL
        QuartzCore ScriptingBridge Security SystemConfiguration VideoToolbox
        WebKit
    )
    LINK_TOKENS=()
    CMAKE_TOKENS=()
    for framework in "${FRAMEWORKS[@]}"; do
        LINK_TOKENS+=(-framework "$framework")
        CMAKE_TOKENS+=("-Wl,-framework,$framework")
    done
    LINK_TOKENS+=(-lz -lbz2 -liconv -lm -lpthread -lc++)
    CMAKE_TOKENS+=(-lz -lbz2 -liconv -lm -lpthread -lc++)
elif [ "$TARGET_OS" = "linux" ]; then
    # The JNI shared library embeds the static archive; bind its symbols
    # locally so non-PIC assembly references (for example FFmpeg's aarch64
    # NEON transforms) resolve inside the DSO instead of requiring preemption.
    LINK_TOKENS=(-u vlc_static_modules -lpthread -lm -ldl -lrt -lresolv -lutil -lstdc++)
    CMAKE_TOKENS=("-Wl,-u,vlc_static_modules" "-Wl,-Bsymbolic" "-Wl,--exclude-libs,ALL" -lpthread -lm -ldl -lrt -lresolv -lutil -lstdc++)
elif [ "$TARGET_OS" = "android" ]; then
    LINK_TOKENS=(-u vlc_static_modules -Bsymbolic -ldl -lm -llog -landroid -lOpenSLES -lGLESv2 -lEGL -latomic -lc++_static -lc++abi)
    CMAKE_TOKENS=("-Wl,-u,vlc_static_modules" "-Wl,-Bsymbolic" -ldl -lm -llog -landroid -lOpenSLES -lGLESv2 -lEGL -latomic -lc++_static -lc++abi)
else
    LINK_TOKENS=(
        -u vlc_static_modules
        # VLC's Windows COM/GUID constants are repeated across plugin objects.
        -Wl,--allow-multiple-definition
        -lws2_32 -lwsock32 -lole32 -loleaut32 -luuid -lshlwapi -lwinmm
        -luser32 -lgdi32 -ladvapi32 -lshell32 -lbcrypt -lcrypt32
        -lstrmiids -lksuser -luxtheme -ldwmapi -loleacc
        -lcomctl32 -lcomdlg32 -lversion -lwinhttp -liphlpapi
        -lsecur32 -lwtsapi32 -ldbghelp -ld3d11 -ldxgi -ld3d9
        -lsynchronization -lmfplat -ldsound -lnetapi32 -lmpr
        -lopengl32 -lglu32 -lwininet -lmsimg32 -lgdiplus
        -lssp -static-libgcc -static-libstdc++
    )
    CMAKE_TOKENS=("-Wl,-u,vlc_static_modules")
    CMAKE_TOKENS+=("${LINK_TOKENS[@]:2}")
    # Threading comes from the MSYS2 runtime matching the compiler headers;
    # link its static archive so the JNI DLL stays self-contained.
    CMAKE_TOKENS+=("-Wl,-Bstatic" "-Wl,--whole-archive" "-lwinpthread" "-Wl,--no-whole-archive" "-Wl,-Bdynamic")
fi

# The linker options are consumed directly by Kotlin/Native's ld invocation.
printf '%s\n' "${LINK_TOKENS[*]}" > "$LINK_FLAGS"

# CMake consumes -Wl,-framework,name tokens (and normal -l flags) through
# target_link_libraries so they appear after the static VLC archive.
LINK_TOKENS_SEMI=""
for token in "${CMAKE_TOKENS[@]}"; do
    LINK_TOKENS_SEMI+="${LINK_TOKENS_SEMI:+;}$token"
done
cat > "$CONFIG_CMAKE" <<EOF
set(VLC_STATIC_LIBRARY "\${CMAKE_CURRENT_LIST_DIR}/../libvlc-full-static.a")
set(VLC_STATIC_INCLUDE_DIR "\${CMAKE_CURRENT_LIST_DIR}/../vlc-prefix/include")
set(VLC_STATIC_LINK_LIBRARIES "$LINK_TOKENS_SEMI")
EOF

touch "$OUT_DIR/.built"
printf '%s\n' "$ARCHIVE_FORMAT" > "$ARCHIVE_STAMP"
echo "Built static VLC for $TARGET: $ARCHIVE"
