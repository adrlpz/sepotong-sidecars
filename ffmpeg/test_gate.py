"""Tests for gate.py: python -m unittest discover -s ffmpeg (from the sidecars root)."""

import json
import unittest
from pathlib import Path

import gate

POLICY = json.loads((Path(__file__).parent / "policy.json").read_text(encoding="utf-8"))
CLEAN_ENCODERS = ["aac", "pcm_s16le", "h264_mf", "h264_nvenc"]


class GateTest(unittest.TestCase):
    def test_parsers(self):
        self.assertEqual(
            gate.parse_buildconf("  configuration:\n    --enable-gpl\n    --enable-version3\n"),
            ["--enable-gpl", "--enable-version3"],
        )
        encoders = " V..... = Video\n ------\n V....D libx264  libx264 H.264\n A....D aac   AAC\n"
        self.assertEqual(gate.parse_encoders(encoders), ["libx264", "aac"])
        filters = "  T.. = Timeline support\n TSC gblur  V->V  Blur.\n ... concat  N->N  Concat.\n"
        self.assertEqual(gate.parse_filters(filters), ["gblur", "concat"])

    def test_rejects_gpl_and_lgpl_v3(self):
        gpl = gate.evaluate(POLICY, ["--enable-gpl", "--enable-version3"], ["libx264", "aac", "pcm_s16le"], POLICY["required_filters"])
        self.assertFalse(gpl["ok"])
        self.assertEqual(gpl["license"], "gpl-3.0-or-later")
        v3 = gate.evaluate(POLICY, ["--enable-version3"], CLEAN_ENCODERS, POLICY["required_filters"])
        self.assertFalse(v3["ok"])

    def test_accepts_clean_lgpl_and_reports_missing_filters(self):
        ok = gate.evaluate(POLICY, ["--enable-shared", "--disable-autodetect"], CLEAN_ENCODERS, POLICY["required_filters"])
        self.assertTrue(ok["ok"], ok)
        self.assertEqual(ok["license"], "lgpl-2.1-or-later")
        fewer = [f for f in POLICY["required_filters"] if f != "loudnorm"]
        missing = gate.evaluate(POLICY, [], CLEAN_ENCODERS, fewer)
        self.assertFalse(missing["ok"])
        self.assertEqual(missing["missing_filters"], ["loudnorm"])

    def test_subtitle_filters_are_required(self):
        # Burned-in subtitles need libass: a build without it must fail the gate.
        no_libass = [f for f in POLICY["required_filters"] if f not in ("ass", "subtitles")]
        r = gate.evaluate(POLICY, [], CLEAN_ENCODERS, no_libass)
        self.assertFalse(r["ok"])
        self.assertEqual(r["missing_filters"], ["ass", "subtitles"])

    def test_hdr_tone_mapping_filters_are_required(self):
        # HDR to SDR needs zimg (zscale) plus tonemap: a build without zimg must fail.
        no_zimg = [f for f in POLICY["required_filters"] if f != "zscale"]
        r = gate.evaluate(POLICY, [], CLEAN_ENCODERS, no_zimg)
        self.assertFalse(r["ok"])
        self.assertEqual(r["missing_filters"], ["zscale"])

    def test_required_encoders_per_target(self):
        # The win64 build must keep Quick Sync (libvpl) next to NVENC, AMF and MF.
        ok = gate.evaluate(POLICY, [], CLEAN_ENCODERS + ["h264_qsv"], POLICY["required_filters"], ["h264_qsv", "h264_mf"])
        self.assertTrue(ok["ok"], ok)
        r = gate.evaluate(POLICY, [], CLEAN_ENCODERS, POLICY["required_filters"], ["h264_qsv", "h264_mf"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["missing_encoders"], ["h264_qsv"])


if __name__ == "__main__":
    unittest.main()
