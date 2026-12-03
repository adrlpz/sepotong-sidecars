#!/usr/bin/env python3
"""FFmpeg license gate for the Sepotong sidecar (standard library only).

usage: gate.py <dir containing ffmpeg or ffmpeg.exe> [--policy ffmpeg/policy.json]
               [--require-encoders h264_qsv,h264_nvenc,...]

Passes (exit 0) only for an LGPL 2.1+ build: no --enable-gpl / --enable-nonfree /
--enable-version3, no GPL or non-free encoders, an H.264 encoder from the allowed list,
and every filter the engine needs. Prints a JSON report either way. The same rules are
compiled into `sepotong-engine doctor` from the same policy.json. CI adds the encoders a
target must have (--require-encoders), so a build cannot silently lose one.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def parse_buildconf(text: str) -> list[str]:
    return [t for t in text.split() if t.startswith("--")]


def parse_encoders(text: str) -> list[str]:
    names = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        caps, name = parts[0], parts[1]
        if len(caps) == 6 and caps[0] in "VASD." and set(caps) <= set("VASDFXB.") and name != "=":
            names.append(name)
    return names


def parse_filters(text: str) -> list[str]:
    names = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) >= 3 and "->" in parts[2]:
            names.append(parts[1])
    return names


def license_from_flags(flags: list[str]) -> str:
    if "--enable-nonfree" in flags:
        return "nonfree"
    if "--enable-gpl" in flags:
        return "gpl-3.0-or-later" if "--enable-version3" in flags else "gpl-2.0-or-later"
    if "--enable-version3" in flags:
        return "lgpl-3.0-or-later"
    return "lgpl-2.1-or-later"


def evaluate(
    policy: dict, flags: list[str], encoders: list[str], filters: list[str], require_encoders: list[str] | None = None
) -> dict:
    wanted = policy["required_encoders"] + [e for e in require_encoders or [] if e not in policy["required_encoders"]]
    report = {
        "license": license_from_flags(flags),
        "forbidden_flags": [f for f in policy["forbidden_configure_flags"] if f in flags],
        "forbidden_encoders": [e for e in policy["forbidden_encoders"] if e in encoders],
        "missing_encoders": [e for e in wanted if e not in encoders],
        "h264_encoders": [e for e in policy["required_h264_encoder_any"] if e in encoders],
        "missing_filters": [f for f in policy["required_filters"] if f not in filters],
        "missing_later_filters": [f for f in policy.get("later_filters", []) if f not in filters],
    }
    report["ok"] = not (
        report["forbidden_flags"]
        or report["forbidden_encoders"]
        or report["missing_encoders"]
        or not report["h264_encoders"]
        or report["missing_filters"]
    )
    return report


def ffmpeg_text(ffmpeg: Path, arg: str) -> str:
    p = subprocess.run(
        [str(ffmpeg), "-hide_banner", arg],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
    )
    if p.returncode != 0:
        raise SystemExit(f"{ffmpeg} {arg} failed ({p.returncode}): {p.stderr.strip()[-400:]}")
    return p.stdout + p.stderr


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="FFmpeg license gate")
    ap.add_argument("bin_dir", type=Path)
    ap.add_argument("--policy", type=Path, default=HERE / "policy.json")
    ap.add_argument("--require-encoders", default="", help="comma-separated encoders this build must have")
    args = ap.parse_args(argv)
    exe = "ffmpeg.exe" if (args.bin_dir / "ffmpeg.exe").exists() else "ffmpeg"
    ffmpeg = args.bin_dir / exe
    if not ffmpeg.exists():
        raise SystemExit(f"no ffmpeg in {args.bin_dir}")
    policy = json.loads(args.policy.read_text(encoding="utf-8"))
    report = evaluate(
        policy,
        parse_buildconf(ffmpeg_text(ffmpeg, "-buildconf")),
        parse_encoders(ffmpeg_text(ffmpeg, "-encoders")),
        parse_filters(ffmpeg_text(ffmpeg, "-filters")),
        [e.strip() for e in args.require_encoders.split(",") if e.strip()],
    )
    report["version"] = ffmpeg_text(ffmpeg, "-version").splitlines()[0]
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
