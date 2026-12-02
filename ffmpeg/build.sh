#!/usr/bin/env bash
# Build FFmpeg for the Sepotong sidecar: LGPL 2.1+, shared libraries, nothing
# autodetected. One recipe for both targets so the license terms are identical.
#
#   tools/ffmpeg/build.sh win64       <out_dir>   # on Ubuntu (mingw-w64 cross build)
#   tools/ffmpeg/build.sh macos-arm64 <out_dir>   # on macOS arm64
#
# Output: <out_dir>/bin (ffmpeg, ffprobe + libraries), <out_dir>/source (exact source
# tarball, changes.diff, BUILD.txt) and <out_dir>/licenses. The license gate runs on the
# target OS afterwards: `sepotong-engine doctor --strict --scope ffmpeg`.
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
mkdir -p "$work" "$prefix/include" "$out"
out="$(cd "$out" && pwd)"

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# --- sources ------------------------------------------------------------------
cd "$work"
tarball="ffmpeg-$FFMPEG_VERSION.tar.xz"
[ -f "$tarball" ] || curl -fsSL --retry 3 -o "$tarball" "https://ffmpeg.org/releases/$tarball"
got="$(sha256 "$tarball")"
if [ "$got" != "$FFMPEG_SHA256" ]; then
  echo "checksum mismatch for $tarball: $got" >&2
  exit 1
fi
rm -rf "ffmpeg-$FFMPEG_VERSION"
tar -xJf "$tarball"
src="$work/ffmpeg-$FFMPEG_VERSION"

flags=(
  --prefix="$prefix"
  --enable-shared --disable-static
  --disable-autodetect          # no library (GPL or otherwise) gets linked in by accident
  --disable-debug --disable-doc --disable-ffplay
  --disable-network
)

case "$target" in
  win64)
    rm -rf nv-codec-headers AMF
    git clone -q --depth 1 --branch "$NV_CODEC_HEADERS_TAG" https://github.com/FFmpeg/nv-codec-headers
    make -C nv-codec-headers PREFIX="$prefix" install >/dev/null
    git clone -q --depth 1 --filter=blob:none --sparse --branch "$AMF_TAG" \
      https://github.com/GPUOpen-LibrariesAndSDKs/AMF
    git -C AMF sparse-checkout set amf/public/include
    mkdir -p "$prefix/include/AMF"
    cp -R AMF/amf/public/include/. "$prefix/include/AMF/"
    cc=x86_64-w64-mingw32-gcc
    # win32 thread model: no libwinpthread-1.dll next to the binaries
    if command -v "$cc-win32" >/dev/null; then cc="$cc-win32"; fi
    export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
    flags+=(
      --target-os=mingw32 --arch=x86_64 --cross-prefix=x86_64-w64-mingw32- --cc="$cc"
      --pkg-config=pkg-config
      --extra-cflags="-I$prefix/include" --extra-ldflags="-static-libgcc"
      --enable-w32threads
      --enable-d3d11va --enable-dxva2 --enable-mediafoundation
      --enable-ffnvcodec --enable-nvenc --enable-nvdec --enable-cuvid
      --enable-amf
    )
    ;;
  macos-arm64)
    flags+=(
      --arch=arm64 --cc=clang
      --enable-videotoolbox --enable-audiotoolbox
      --install-name-dir=@loader_path
      --extra-cflags="-mmacosx-version-min=$MACOS_MIN"
      --extra-ldflags="-mmacosx-version-min=$MACOS_MIN"
    )
    ;;
  *)
    echo "unknown target: $target" >&2
    exit 2
    ;;
esac

# --- build --------------------------------------------------------------------
cd "$src"
if ! ./configure "${flags[@]}" >"$work/configure.log" 2>&1; then
  tail -40 "$work/configure.log" >&2
  tail -40 ffbuild/config.log >&2 || true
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
    if grep -iE '^(libgcc|libwinpthread|libstdc|zlib|libiconv)' "$work/imports.txt"; then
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
mkdir -p "$lic"
cp "$src/COPYING.LGPLv2.1" "$lic/FFmpeg-COPYING.LGPLv2.1.txt"
cp "$src/LICENSE.md" "$lic/FFmpeg-LICENSE.md"
if [ "$target" = win64 ]; then
  sed -n '1,30p' "$work/nv-codec-headers/include/ffnvcodec/nvEncodeAPI.h" >"$lic/nv-codec-headers-notice.txt"
  cp "$work/AMF/LICENSE.txt" "$lic/AMF-LICENSE.txt"
fi

# Exact corresponding source, published next to the binaries (LGPL section 4).
srcout="$out/source"
mkdir -p "$srcout"
cp "$work/$tarball" "$srcout/"
: >"$srcout/changes.diff" # the release tarball is used without patches
{
  echo "FFmpeg $FFMPEG_VERSION for Sepotong ($target)"
  echo "source: https://ffmpeg.org/releases/$tarball (sha256 $FFMPEG_SHA256), unmodified"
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
