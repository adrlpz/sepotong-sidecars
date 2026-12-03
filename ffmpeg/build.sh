#!/usr/bin/env bash
# Build FFmpeg for the Sepotong sidecar: LGPL 2.1+, shared libraries, nothing
# autodetected. One recipe for both targets so the license terms are identical.
#
#   ffmpeg/build.sh win64       <out_dir>   # on Ubuntu (mingw-w64 cross build)
#   ffmpeg/build.sh macos-arm64 <out_dir>   # on macOS arm64
#
# Needs: curl, make, pkg-config, meson (>= 0.64), ninja, autoconf, automake, libtool;
# nasm, cmake and mingw-w64 for win64.
#
# Subtitles: libass with FreeType, HarfBuzz and FriBidi, built as static libraries and
# linked into libavfilter. Fonts come from the OS (DirectWrite on Windows, CoreText on
# macOS) plus the app's own font folder; no fontconfig.
# HDR to SDR: zimg (zscale filter), static, in libavfilter.
# Intel Quick Sync (win64): the libvpl dispatcher, static; it loads the runtime that comes
# with the Intel graphics driver, so machines without one fall back to other encoders.
# C++ runtimes are linked statically (libstdc++) or are the OS's own (libc++ on macOS).
#
# Output: <out_dir>/bin (ffmpeg, ffprobe + libraries), <out_dir>/source (exact source
# tarballs of FFmpeg and every library linked into it, changes.diff, BUILD.txt) and
# <out_dir>/licenses. The license gate runs on the target OS afterwards:
# `python3 ffmpeg/gate.py <out_dir>/bin` or `sepotong-engine doctor --strict --scope ffmpeg`.
# Rules: docs/research/legal.md section 1.
set -euo pipefail

usage="usage: build.sh <win64|macos-arm64> <out_dir>"
target="${1:?$usage}"
out="${2:?$usage}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../versions.env
. "$here/../versions.env"

work="${WORK_DIR:-$PWD/_ffbuild/$target}"
prefix="$work/prefix"
jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
mkdir -p "$work" "$prefix/include" "$prefix/lib/pkgconfig" "$out"
out="$(cd "$out" && pwd)"

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# fetch [-o <file>] <sha256> <url> [<mirror url>...]: download into $work once (as <file>,
# default the URL's file name) from the first URL that works, verify against the pinned
# SHA-256, unpack fresh into $work/<file without .tar.*>. Mirrors only change where the
# bytes come from, never what is built.
fetch() {
  local file="" want url got dir
  if [ "$1" = -o ]; then
    file="$2"
    shift 2
  fi
  want="$1"
  shift
  [ -n "$file" ] || file="$(basename "$1")"
  if [ -f "$work/$file" ] && [ "$(sha256 "$work/$file")" != "$want" ]; then
    rm -f "$work/$file"
  fi
  if [ ! -f "$work/$file" ]; then
    for url in "$@"; do
      # a stalled server (no bytes for 30 s) fails fast instead of eating the job timeout
      if curl -fsSL --retry 2 --retry-delay 5 --connect-timeout 20 --speed-limit 1024 --speed-time 30 \
        -o "$work/$file.part" "$url"; then
        mv "$work/$file.part" "$work/$file"
        break
      fi
      echo "download failed, trying the next mirror: $url" >&2
      rm -f "$work/$file.part"
    done
  fi
  if [ ! -f "$work/$file" ]; then
    echo "could not download $file" >&2
    exit 1
  fi
  got="$(sha256 "$work/$file")"
  if [ "$got" != "$want" ]; then
    echo "checksum mismatch for $file: $got" >&2
    exit 1
  fi
  # GitHub tag archives name their top folder after the tag (zimg-release-3.0.6), so
  # every tarball is unpacked under a folder named after the file instead.
  dir="$work/${file%.tar.*}"
  rm -rf "$dir"
  mkdir -p "$dir"
  tar -xf "$work/$file" -C "$dir" --strip-components=1
}

# --- sources ------------------------------------------------------------------
fetch "$FFMPEG_SHA256" "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
# FreeType's official downloads (SourceForge, Savannah) plus a Savannah mirror: Savannah
# answered 502/504 and stalled for 20+ minutes on 2026-12-02, failing both CI builds.
fetch "$FREETYPE_SHA256" \
  "https://downloads.sourceforge.net/project/freetype/freetype2/$FREETYPE_VERSION/freetype-$FREETYPE_VERSION.tar.xz" \
  "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz" \
  "https://mirror.csclub.uwaterloo.ca/nongnu/freetype/freetype-$FREETYPE_VERSION.tar.xz"
fetch "$FRIBIDI_SHA256" "https://github.com/fribidi/fribidi/releases/download/v$FRIBIDI_VERSION/fribidi-$FRIBIDI_VERSION.tar.xz"
fetch "$HARFBUZZ_SHA256" "https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VERSION/harfbuzz-$HARFBUZZ_VERSION.tar.xz"
fetch "$LIBASS_SHA256" "https://github.com/libass/libass/releases/download/$LIBASS_VERSION/libass-$LIBASS_VERSION.tar.xz"
fetch -o "zimg-$ZIMG_VERSION.tar.gz" "$ZIMG_SHA256" \
  "https://github.com/sekrit-twc/zimg/archive/refs/tags/release-$ZIMG_VERSION.tar.gz"
src="$work/ffmpeg-$FFMPEG_VERSION"
dep_tarballs=(
  "freetype-$FREETYPE_VERSION.tar.xz"
  "fribidi-$FRIBIDI_VERSION.tar.xz"
  "harfbuzz-$HARFBUZZ_VERSION.tar.xz"
  "libass-$LIBASS_VERSION.tar.xz"
  "zimg-$ZIMG_VERSION.tar.gz"
)
if [ "$target" = win64 ]; then
  fetch -o "libvpl-$LIBVPL_VERSION.tar.gz" "$LIBVPL_SHA256" \
    "https://github.com/intel/libvpl/archive/refs/tags/v$LIBVPL_VERSION.tar.gz"
  dep_tarballs+=("libvpl-$LIBVPL_VERSION.tar.gz")
fi

# Only our own static libraries may satisfy pkg-config lookups (never the host's or
# Homebrew's).
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
unset PKG_CONFIG_PATH

flags=(
  --prefix="$prefix"
  --enable-shared --disable-static
  --disable-autodetect          # no library (GPL or otherwise) gets linked in by accident
  --disable-debug --disable-doc --disable-ffplay
  --disable-network
  --pkg-config=pkg-config --pkg-config-flags=--static
  --enable-libass --enable-libfreetype --enable-libharfbuzz --enable-libfribidi
  --enable-libzimg
)
meson_common=(
  --prefix="$prefix" --libdir=lib
  --buildtype=release --default-library=static --wrap-mode=nodownload
)

case "$target" in
  win64)
    rm -rf "$work/nv-codec-headers" "$work/AMF"
    git clone -q --depth 1 --branch "$NV_CODEC_HEADERS_TAG" https://github.com/FFmpeg/nv-codec-headers "$work/nv-codec-headers"
    make -C "$work/nv-codec-headers" PREFIX="$prefix" install >/dev/null
    git clone -q --depth 1 --filter=blob:none --sparse --branch "$AMF_TAG" \
      https://github.com/GPUOpen-LibrariesAndSDKs/AMF "$work/AMF"
    git -C "$work/AMF" sparse-checkout set amf/public/include
    mkdir -p "$prefix/include/AMF"
    cp -R "$work/AMF/amf/public/include/." "$prefix/include/AMF/"
    cc=x86_64-w64-mingw32-gcc
    cxx=x86_64-w64-mingw32-g++
    # win32 thread model: no libwinpthread-1.dll next to the binaries
    if command -v "$cc-win32" >/dev/null; then cc="$cc-win32"; fi
    if command -v "$cxx-win32" >/dev/null; then cxx="$cxx-win32"; fi
    cat >"$work/cross-win64.ini" <<EOF
[binaries]
c = '$cc'
cpp = '$cxx'
ar = 'x86_64-w64-mingw32-ar'
strip = 'x86_64-w64-mingw32-strip'
windres = 'x86_64-w64-mingw32-windres'
nasm = 'nasm'
pkg-config = 'pkg-config'

[properties]
pkg_config_libdir = '$prefix/lib/pkgconfig'

[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF
    meson_common+=(--cross-file="$work/cross-win64.ini")
    cat >"$work/cross-win64.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR AMD64)
set(CMAKE_C_COMPILER $cc)
set(CMAKE_CXX_COMPILER $cxx)
set(CMAKE_RC_COMPILER x86_64-w64-mingw32-windres)
EOF
    libass_fonts=(-Ddirectwrite=enabled -Dcoretext=disabled)
    # The mingw toolchain also has libstdc++ as a DLL: name the static archive so the C++
    # runtime ends up inside the FFmpeg DLLs, not in a libstdc++-6.dll next to them.
    static_cxx="-l:libstdc++.a"
    zimg_conf=(--host=x86_64-w64-mingw32 CC="$cc" CXX="$cxx" STL_LIBS="$static_cxx")
    flags+=(
      --target-os=mingw32 --arch=x86_64 --cross-prefix=x86_64-w64-mingw32- --cc="$cc" --cxx="$cxx"
      --extra-cflags="-I$prefix/include"
      # HarfBuzz is C++: keep its runtime inside the DLLs instead of shipping
      # libstdc++-6.dll and libgcc_s_seh-1.dll.
      --extra-ldflags="-static-libgcc -static-libstdc++"
      --enable-w32threads
      --enable-d3d11va --enable-dxva2 --enable-mediafoundation
      --enable-ffnvcodec --enable-nvenc --enable-nvdec --enable-cuvid
      --enable-amf
      --enable-libvpl
    )
    ;;
  macos-arm64)
    min="-mmacosx-version-min=$MACOS_MIN"
    meson_common+=(
      -Dc_args="$min" -Dcpp_args="$min" -Dc_link_args="$min" -Dcpp_link_args="$min"
    )
    libass_fonts=(-Dcoretext=enabled -Ddirectwrite=disabled)
    # libc++ is part of macOS (/usr/lib/libc++.1.dylib).
    zimg_conf=(CC=clang CXX=clang++ CFLAGS="$min" CXXFLAGS="$min" LDFLAGS="$min" STL_LIBS=-lc++)
    # Homebrew installs GNU libtoolize as glibtoolize.
    if ! command -v libtoolize >/dev/null && command -v glibtoolize >/dev/null; then
      export LIBTOOLIZE=glibtoolize
    fi
    flags+=(
      --arch=arm64 --cc=clang --cxx=clang++
      --enable-videotoolbox --enable-audiotoolbox
      --install-name-dir=@loader_path
      --extra-cflags="$min -I$prefix/include"
      --extra-ldflags="$min"
    )
    ;;
  *)
    echo "unknown target: $target" >&2
    exit 2
    ;;
esac

# --- libass and its dependencies (static) -------------------------------------
build_meson() {
  local name="$1" dir="$2"
  shift 2
  rm -rf "$work/build-$name"
  if ! meson setup "$work/build-$name" "$dir" "${meson_common[@]}" "$@" >"$work/meson-$name.log" 2>&1; then
    tail -60 "$work/meson-$name.log" >&2
    exit 1
  fi
  if ! ninja -C "$work/build-$name" install >"$work/ninja-$name.log" 2>&1; then
    tail -60 "$work/ninja-$name.log" >&2
    exit 1
  fi
  echo "built $name"
}

# HVF (Apple's hierarchical variable fonts) links /usr/lib/libhvf.dylib, which older
# macOS releases than the build runner's may not have; subtitles never need it.
build_meson freetype "$work/freetype-$FREETYPE_VERSION" \
  -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=disabled \
  -Dhvf=disabled -Dtests=disabled
build_meson fribidi "$work/fribidi-$FRIBIDI_VERSION" \
  -Ddocs=false -Dbin=false -Dtests=false
build_meson harfbuzz "$work/harfbuzz-$HARFBUZZ_VERSION" \
  -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled -Dchafa=disabled \
  -Dpng=disabled -Dzlib=disabled -Dicu=disabled -Draster=disabled -Dvector=disabled \
  -Dgpu=disabled -Dgpu_demo=disabled -Dsubset=disabled -Dtests=disabled \
  -Dintrospection=disabled -Ddocs=disabled -Dutilities=disabled -Dbenchmark=disabled
build_meson libass "$work/libass-$LIBASS_VERSION" \
  "${libass_fonts[@]}" -Dfontconfig=disabled -Dlibunibreak=disabled \
  -Dtest=disabled -Dcompare=disabled -Dprofile=disabled -Dfuzz=disabled -Dcheckasm=disabled

# --- zimg (static; the tag archive has no configure script yet) -----------------
zdir="$work/zimg-$ZIMG_VERSION"
if ! (cd "$zdir" && ./autogen.sh && ./configure --prefix="$prefix" --libdir="$prefix/lib" \
  --enable-static --disable-shared "${zimg_conf[@]}") >"$work/configure-zimg.log" 2>&1; then
  tail -60 "$work/configure-zimg.log" >&2
  exit 1
fi
if ! (make -C "$zdir" -j"$jobs" && make -C "$zdir" install) >"$work/make-zimg.log" 2>&1; then
  tail -60 "$work/make-zimg.log" >&2
  exit 1
fi
echo "built zimg"

# --- libvpl dispatcher (static, win64) --------------------------------------------
if [ "$target" = win64 ]; then
  rm -rf "$work/build-libvpl"
  if ! { cmake -S "$work/libvpl-$LIBVPL_VERSION" -B "$work/build-libvpl" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$work/cross-win64.cmake" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=OFF -DINSTALL_EXAMPLES=OFF &&
    ninja -C "$work/build-libvpl" install; } >"$work/build-libvpl.log" 2>&1; then
    tail -60 "$work/build-libvpl.log" >&2
    exit 1
  fi
  # vpl.pc names no C++ runtime, which a C program linking the static dispatcher needs.
  sed -i -e "s|^Libs: .*|& $static_cxx|" "$prefix/lib/pkgconfig/vpl.pc"
  echo "built libvpl"
fi

# --- build FFmpeg ---------------------------------------------------------------
cd "$src"
if ! ./configure "${flags[@]}" >"$work/configure.log" 2>&1; then
  tail -40 "$work/configure.log" >&2
  tail -60 ffbuild/config.log >&2 || true
  exit 1
fi
grep -E "^License:" "$work/configure.log"
if ! grep -q "^License: LGPL version 2.1 or later" "$work/configure.log"; then
  echo "configure did not produce an LGPL 2.1+ build" >&2
  exit 1
fi
make -j"$jobs" >/dev/null
make install >/dev/null

# --- package ------------------------------------------------------------------
bin="$out/bin"
rm -rf "$bin"
mkdir -p "$bin"
case "$target" in
  win64)
    cp "$prefix"/bin/ffmpeg.exe "$prefix"/bin/ffprobe.exe "$prefix"/bin/*.dll "$bin/"
    # Only Windows system DLLs and FFmpeg's own DLLs may be imported.
    for f in "$bin"/*.exe "$bin"/*.dll; do
      x86_64-w64-mingw32-objdump -p "$f" | awk '/DLL Name:/ {print $3}'
    done | sort -u >"$work/imports.txt"
    cat "$work/imports.txt"
    if grep -iE '^(libgcc|libwinpthread|libstdc|zlib|libiconv|libass|libfreetype|libharfbuzz|libfribidi|libzimg|libvpl|libmfx)' "$work/imports.txt"; then
      echo "unexpected runtime DLL dependency" >&2
      exit 1
    fi
    ;;
  macos-arm64)
    cp "$prefix"/bin/ffmpeg "$prefix"/bin/ffprobe "$bin/"
    # One real file per library under the name its install id points to
    # (@loader_path/libavcodec.62.dylib); the extra symlinks are not needed.
    for f in "$prefix"/lib/lib*.dylib; do
      name="$(basename "$f")"
      if [[ "$name" =~ ^lib[a-z0-9_]+\.[0-9]+\.dylib$ ]]; then cp -L "$f" "$bin/$name"; fi
    done
    otool -L "$bin/ffmpeg" "$bin/ffprobe" "$bin"/*.dylib | awk 'NF > 1 {print $1}' | sort -u >"$work/imports.txt"
    cat "$work/imports.txt"
    if grep -vE '^(@loader_path/|/System/Library/|/usr/lib/)' "$work/imports.txt"; then
      echo "unexpected dylib dependency" >&2
      exit 1
    fi
    # /usr/lib libraries that are not on every supported macOS release
    if grep -E '^/usr/lib/libhvf' "$work/imports.txt"; then
      echo "dylib dependency missing on older macOS releases" >&2
      exit 1
    fi
    find "$bin" -type f -exec codesign --force --sign - {} \;
    ;;
esac

lic="$out/licenses"
rm -rf "$lic"
mkdir -p "$lic"
cp "$src/COPYING.LGPLv2.1" "$lic/FFmpeg-COPYING.LGPLv2.1.txt"
cp "$src/LICENSE.md" "$lic/FFmpeg-LICENSE.md"
cp "$work/libass-$LIBASS_VERSION/COPYING" "$lic/libass-COPYING.txt"
cp "$work/fribidi-$FRIBIDI_VERSION/COPYING" "$lic/FriBidi-COPYING.txt"
cp "$work/harfbuzz-$HARFBUZZ_VERSION/COPYING" "$lic/HarfBuzz-COPYING.txt"
# Unicode USE tables from Microsoft compiled into HarfBuzz (MIT).
cp "$work/harfbuzz-$HARFBUZZ_VERSION/src/ms-use/COPYING" "$lic/HarfBuzz-ms-use-COPYING.txt"
# FreeType is dual licensed (FTL or GPLv2); Sepotong uses it under the FTL, which asks
# for this credit (with the year of the FreeType release) in the documentation.
cp "$work/freetype-$FREETYPE_VERSION/docs/FTL.TXT" "$lic/FreeType-FTL-LICENSE.txt"
ft_year="$(grep -m1 -oE 'Copyright \(C\) [0-9]{4}-[0-9]{4}' "$work/freetype-$FREETYPE_VERSION/include/freetype/freetype.h" | grep -oE '[0-9]{4}$')"
echo "Portions of this software are copyright (c) ${ft_year:?} The FreeType Project (www.freetype.org). All rights reserved." \
  >"$lic/FreeType-NOTICE.txt"
cp "$work/zimg-$ZIMG_VERSION/COPYING" "$lic/zimg-COPYING.txt"
if [ "$target" = win64 ]; then
  sed -n '1,30p' "$work/nv-codec-headers/include/ffnvcodec/nvEncodeAPI.h" >"$lic/nv-codec-headers-notice.txt"
  cp "$work/AMF/LICENSE.txt" "$lic/AMF-LICENSE.txt"
  # Only the dispatcher (libvpl/, api/) is built; third-party-programs.txt covers the
  # tests and examples, which are not.
  cp "$work/libvpl-$LIBVPL_VERSION/LICENSE" "$lic/libvpl-LICENSE.txt"
fi

# Exact corresponding source, published next to the binaries (LGPL section 4): FFmpeg
# and every library linked into its DLLs, unmodified release tarballs.
srcout="$out/source"
rm -rf "$srcout"
mkdir -p "$srcout"
cp "$work/ffmpeg-$FFMPEG_VERSION.tar.xz" "$srcout/"
for t in "${dep_tarballs[@]}"; do cp "$work/$t" "$srcout/"; done
: >"$srcout/changes.diff" # the release tarballs are used without patches
{
  echo "FFmpeg $FFMPEG_VERSION for Sepotong ($target)"
  echo "source: https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz (sha256 $FFMPEG_SHA256), unmodified"
  echo "linked statically into libavfilter (unmodified release tarballs):"
  echo "  freetype $FREETYPE_VERSION (FTL) sha256 $FREETYPE_SHA256"
  echo "  fribidi $FRIBIDI_VERSION (LGPL 2.1+) sha256 $FRIBIDI_SHA256"
  echo "  harfbuzz $HARFBUZZ_VERSION (MIT) sha256 $HARFBUZZ_SHA256"
  echo "  libass $LIBASS_VERSION (ISC) sha256 $LIBASS_SHA256"
  echo "  zimg $ZIMG_VERSION (WTFPL) sha256 $ZIMG_SHA256 (github tag release-$ZIMG_VERSION, autoreconf)"
  echo "  meson options: ${meson_common[*]//$prefix/<prefix>} (per library: see ffmpeg/build.sh)"
  if [ "$target" = win64 ]; then
    echo "linked statically into libavutil, libavcodec, libavfilter:"
    echo "  libvpl $LIBVPL_VERSION (MIT) sha256 $LIBVPL_SHA256 (github tag v$LIBVPL_VERSION, dispatcher only)"
    echo "  libstdc++ from the mingw-w64 GCC (GCC Runtime Library Exception)"
    echo "headers: nv-codec-headers $NV_CODEC_HEADERS_TAG, AMF $AMF_TAG"
  fi
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "configure:"
  printf '  %s\n' "${flags[@]}"
  grep -E "^License:" "$work/configure.log"
} >"$srcout/BUILD.txt"
cp "$srcout/BUILD.txt" "$out/BUILD.txt"
echo "done: $out"
