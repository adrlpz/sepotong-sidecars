# Sepotong sidecars

Build recipes for the command-line tools bundled with the Sepotong desktop app: FFmpeg
and whisper.cpp for Windows x64 and macOS arm64. Published openly so anyone can see how
the binaries are made and rebuild them.

| Tool | Version | License | Built as |
|---|---|---|---|
| FFmpeg | see `versions.env` | LGPL 2.1 or later | shared libraries, `--disable-autodetect`, no `--enable-gpl` / `--enable-nonfree` / `--enable-version3`, no network protocols |
| libass, FreeType, HarfBuzz, FriBidi | see `versions.env` | ISC, FTL, MIT, LGPL 2.1+ | static libraries linked into libavfilter for burned-in subtitles; fonts from DirectWrite (Windows) or CoreText (macOS), no fontconfig |
| zimg | see `versions.env` | WTFPL | static library linked into libavfilter (`zscale`) for HDR to SDR |
| libvpl (dispatcher) | see `versions.env` | MIT | Windows only, static; loads the Quick Sync runtime of the Intel graphics driver (`h264_qsv`) |
| nv-codec-headers, AMF headers | see `versions.env` | MIT | headers only (Windows); drivers load at runtime |
| whisper.cpp | see `versions.env` | MIT | Windows: MSVC, CPU variants + Vulkan as separate DLLs, UTF-8 manifest; macOS: static, Metal embedded |

## FFmpeg and the LGPL

- The app runs `ffmpeg` and `ffprobe` as separate programs and never links FFmpeg into
  its own code.
- Every release contains the exact source used (`ffmpeg-<version>-source.zip`: the
  unmodified release tarballs of FFmpeg and of every library linked into it, an empty
  `changes.diff` and `BUILD.txt` with the configure line), next to the binaries.
- You may replace the FFmpeg libraries in an installed app with your own build.
- `ffmpeg/gate.py` fails the build unless it is LGPL 2.1+, has no GPL or non-free encoders
  (libx264, libx265, libxvid, libfdk_aac) and has the filters the app needs. CI also names
  the encoders each target must keep (`--require-encoders`).
- The C++ runtime of zimg and libvpl is linked statically on Windows (libstdc++, under the
  GCC Runtime Library Exception) and is the system's libc++ on macOS.
- FFmpeg is a trademark of Fabrice Bellard, originator of the FFmpeg project.

## Rebuild

```sh
bash ffmpeg/build.sh win64 dist/ffmpeg-win64          # Ubuntu: mingw-w64, nasm, meson, ninja, cmake, autotools
bash ffmpeg/build.sh macos-arm64 dist/ffmpeg-macos-arm64  # macOS arm64: meson, ninja, pkgconf, autotools
python3 ffmpeg/gate.py dist/ffmpeg-macos-arm64/bin
pwsh whisper/build-windows.ps1 -Out dist/whisper-win64   # Windows, VS + Vulkan SDK
bash whisper/build-macos.sh dist/whisper-macos-arm64
```

CI (`.github/workflows/build.yml`) runs the same commands. A `v*` tag publishes a release
with the zips, `THIRD_PARTY_NOTICES.txt` and `SHA256SUMS.txt`.
