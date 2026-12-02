#!/usr/bin/env bash
# Build whisper.cpp for the Sepotong sidecar on macOS arm64: one static whisper-cli with
# the Metal shaders embedded, ad-hoc signed.
#
#   tools/whisper/build-macos.sh <out_dir>     # writes <out_dir>/whisper-metal/whisper-cli
set -euo pipefail

out="${1:?usage: build-macos.sh <out_dir>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../versions.env
. "$here/../versions.env"

work="${WORK_DIR:-$PWD/_whisperbuild}"
mkdir -p "$work" "$out"
out="$(cd "$out" && pwd)"
rm -rf "$work/whisper.cpp" "$work/build"
git clone -q --depth 1 --branch "$WHISPER_CPP_TAG" https://github.com/ggml-org/whisper.cpp "$work/whisper.cpp"

cmake -S "$work/whisper.cpp" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_SDL2=OFF \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN"
# whisper-cli plus the Silero VAD segmenter the engine runs before transcribing
tools=(whisper-cli whisper-vad-speech-segments)
cmake --build "$work/build" --config Release -j "$(sysctl -n hw.ncpu)" --target "${tools[@]}"

dest="$out/whisper-metal"
rm -rf "$dest"
mkdir -p "$dest"
for t in "${tools[@]}"; do
  cp "$work/build/bin/$t" "$dest/"
  codesign --force --sign - "$dest/$t"
  deps="$(otool -L "$dest/$t" | awk 'NF > 1 {print $1}')"
  echo "$deps"
  if echo "$deps" | grep -vE '^(/System/Library/|/usr/lib/)'; then
    echo "unexpected dylib dependency in $t" >&2
    exit 1
  fi
  "$dest/$t" --help >/dev/null
done

cp "$work/whisper.cpp/LICENSE" "$out/whisper.cpp-LICENSE.txt"
echo "whisper.cpp $WHISPER_CPP_TAG (git $(git -C "$work/whisper.cpp" rev-parse HEAD)), macOS arm64 Metal (embedded), min $MACOS_MIN, built $(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$out/BUILD.txt"
echo "done: $out"
