"""Tests for gen_notices.py: python -m unittest discover -s notices (from the sidecars root)."""

import tempfile
import unittest
from pathlib import Path

import gen_notices


class GenNoticesTest(unittest.TestCase):
    def test_collects_notices_in_any_letter_case_and_models(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ffmpeg-win64"
            (root / "licenses").mkdir(parents=True)
            (root / "bin").mkdir()
            (root / "licenses" / "FFmpeg-COPYING.LGPLv2.1.txt").write_text("LGPL text")
            (root / "licenses" / "nv-codec-headers-notice.txt").write_text("MIT-style header")
            (root / "BUILD.txt").write_text("configure line")
            (root / "bin" / "avcodec-63.dll").write_bytes(b"MZ")
            text = gen_notices.render([root])
            for expected in ("ffmpeg-win64/licenses/nv-codec-headers-notice.txt", "MIT-style header",
                             "LGPL text", "configure line", "OpenAI", "Silero"):
                self.assertIn(expected, text)
            self.assertNotIn("avcodec-63.dll", text)

    def test_directory_without_notices_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "empty"
            empty.mkdir()
            with self.assertRaises(SystemExit):
                gen_notices.render([empty])


if __name__ == "__main__":
    unittest.main()
