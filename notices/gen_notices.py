#!/usr/bin/env python3
"""Assemble THIRD_PARTY_NOTICES.txt for a Sepotong build.

usage: gen_notices.py --out THIRD_PARTY_NOTICES.txt DIR [DIR ...]

Each DIR is a sidecar build output (for example dist/ffmpeg-win64, dist/whisper-win64).
Every license, notice and BUILD.txt file found under it is copied in verbatim, grouped
by directory. Notices for the downloaded models (OpenAI Whisper weights, Silero VAD)
are added as well, because they are fetched at first run rather than built.
Rules: docs/research/legal.md sections 1 and 3.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

MIT = """Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""

MODELS = [
    (
        "OpenAI Whisper model weights (converted to ggml by the whisper.cpp project)",
        "https://github.com/openai/whisper, https://huggingface.co/ggerganov/whisper.cpp",
        "Copyright (c) 2022 OpenAI",
    ),
    (
        "Silero VAD model (ggml conversion)",
        "https://github.com/snakers4/silero-vad, https://huggingface.co/ggml-org/whisper-vad",
        "Copyright (c) 2020-present Silero Team",
    ),
]

KEYWORDS = ("license", "copying", "notice")
RULE = "=" * 78


def is_notice(p: Path) -> bool:
    """License, copying and notice files (any letter case) plus build records."""
    name = p.name.lower()
    return p.name == "BUILD.txt" or any(k in name for k in KEYWORDS)


def collect(root: Path) -> list[Path]:
    return sorted(p for p in root.rglob("*") if p.is_file() and is_notice(p))


def render(dirs: list[Path]) -> str:
    parts = [
        "Sepotong - third-party notices",
        "",
        "Sepotong bundles or downloads the components below. FFmpeg is used as a separate",
        "program under the GNU LGPL version 2.1 or later; its exact source code is published",
        "next to every installer, and you may replace the FFmpeg libraries with your own build.",
        "",
    ]
    for d in dirs:
        files = collect(d)
        if not files:
            raise SystemExit(f"no license files under {d}")
        for f in files:
            parts += [RULE, f"{d.name}/{f.relative_to(d).as_posix()}", RULE, "", f.read_text(encoding="utf-8", errors="replace").rstrip(), ""]
    for name, url, copyright_line in MODELS:
        parts += [RULE, name, url, RULE, "", "MIT License", "", copyright_line, "", MIT, ""]
    return "\n".join(parts) + "\n"


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("dirs", nargs="+", type=Path)
    args = ap.parse_args(argv)
    missing = [d for d in args.dirs if not d.is_dir()]
    if missing:
        raise SystemExit(f"not a directory: {', '.join(map(str, missing))}")
    args.out.write_text(render(args.dirs), encoding="utf-8", newline="\n")
    print(f"wrote {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
