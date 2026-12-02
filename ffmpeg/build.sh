#!/usr/bin/env bash
# Build FFmpeg for the Sepotong sidecar: LGPL 2.1+, shared libraries, nothing
# autodetected. One recipe for both targets so the license terms are identical.
#
#   ffmpeg/build.sh win64       <out_dir>   # on Ubuntu (mingw-w64 cross build)
#   ffmpeg/build.sh macos-arm64 <out_dir>   # on macOS arm64
#
# Needs: curl, make, pkg-config, meson (>= 0.64), ninja; nasm and mingw-w64 for win64.
#
# Subtitles: libass with FreeType, HarfBuzz and FriBidi, built as static libraries and
# linked into libavfilter. Fonts come from the OS (DirectWrite on Windows, CoreText on
# macOS) plus the app's own font folder; no fontconfig.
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

# fetch <url> <sha256>: download into $work once, verify, unpack fresh.
fetch() {
  local url="$1" want="$2" file
  file="$(basename "$url")"
  [ -f "$work/$file" ] || curl -fsSL --retry 3 -o "$work/$file" "$url"
  local got
  got="$(sha256 "$work/$file")"
  if [ "$got" != "$want" ]; then
    echo "checksum mismatch for $file: $got" >&2
    exit 1
  fi
  rm -rf "$work/${file%.tar.xz}"
  tar -xJf "$work/$file" -C "$work"
}

# --- sources ------------------------------------------------------------------
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256"
fetch "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz" "$FREETYPE_SHA256"
fetch "https://github.com/fribidi/fribidi/releases/download/v$FRIBIDI_VERSION/fribidi-$FRIBIDI_VERSION.tar.xz" "$FRIBIDI_SHA256"
fetch "https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VERSION/harfbuzz-$HARFBUZZ_VERSION.tar.xz" "$HARFBUZZ_SHA256"
fetch "https://github.com/libass/libass/releases/download/$LIBASS_VERSION/libass-$LIBASS_VERSION.tar.xz" "$LIBASS_SHA256"
src="$work/ffmpeg-$FFMPEG_VERSION"
dep_tarballs=(
  "freetype-$FREETYPE_VERSION.tar.xz"
  "fribidi-$FRIBIDI_VERSION.tar.xz"
  "harfbuzz-$HARFBUZZ_VERSION.tar.xz"
  "libass-$LIBASS_VERSION.tar.xz"
)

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
    libass_fonts=(-Ddirectwrite=enabled -Dcoretext=disabled)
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
    )
    ;;
  macos-arm64)
    min="-mmacosx-version-min=$MACOS_MIN"
    meson_common+=(
      -Dc_args="$min" -Dcpp_args="$min" -Dc_link_args="$min" -Dcpp_link_args="$min"
    )
    libass_fonts=(-Dcoretext=enabled -Ddirectwrite=disabled)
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

build_meson freetype "$work/freetype-$FREETYPE_VERSION" \
  -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=disabled \
  -Dtests=disabled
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
    if grep -iE '^(libgcc|libwinpthread|libstdc|zlib|libiconv|libass|libfreetype|libharfbuzz|libfribidi)' "$work/imports.txt"; then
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
if [ "$target" = win64 ]; then
  sed -n '1,30p' "$work/nv-codec-headers/include/ffnvcodec/nvEncodeAPI.h" >"$lic/nv-codec-headers-notice.txt"
  cp "$work/AMF/LICENSE.txt" "$lic/AMF-LICENSE.txt"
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
  echo "  meson options: ${meson_common[*]//$prefix/<prefix>} (per library: see ffmpeg/build.sh)"
  if [ "$target" = win64 ]; then
    echo "headers: nv-codec-headers $NV_CODEC_HEADERS_TAG, AMF $AMF_TAG"
  fi
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "configure:"
  printf '  %s\n' "${flags[@]}"
  grep -E "^License:" "$work/configure.log"
} >"$srcout/BUILD.txt"
cp "$srcout/BUILD.txt" "$out/BUILD.txt"
echo "done: $out"
