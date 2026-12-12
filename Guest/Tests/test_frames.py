import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from analyze_frames import analyze, decode, read_log, read_video
from instrument_cocoa import instrument


def row(code: int) -> bytes:
    data = bytearray([25, 25, 112] * 640)

    def bar(start, size, rgb):
        data[3 * start:3 * (start + size)] = bytes(rgb) * size

    bar(142, 12, [255, 20, 147])
    for index in range(16):
        bar(156 + index * 18, 16, [255, 255, 255] if code & (1 << index) else [0, 128, 128])
    bar(446, 12, [255, 215, 0])
    return bytes(data)


class FrameAnalysisTests(unittest.TestCase):
    def test_guards_order_and_corruption(self):
        for code in (0, 1, 13, 255, 256, 3020, 32768, 65535):
            self.assertEqual(decode(row(code)), code)
        self.assertIsNone(decode(row(10)[:446 * 3]))
        self.assertIsNone(decode(bytes(1920)))
        broken = bytearray(row(42))
        broken[156 * 3:172 * 3] = bytes(16 * 3)
        self.assertIsNone(decode(broken))

    def test_duplicates_gaps_timing_and_warmup(self):
        frames = [(0, 12), (1, 13), (1.05, 13), (1.1, 14), (1.2, 16), (1.21, 16)]
        run = analyze("cocoa-draw", frames)[0]
        self.assertEqual(run["distinctFrames"], 3)
        self.assertEqual(run["repeatedSamples"], 2)
        self.assertEqual(run["unobservedCodes"], 1)
        self.assertEqual(run["distinctFramesPerSecond"], 10)
        self.assertEqual(run["transitionMs"]["p95"], 100)
        self.assertEqual(run["sampleSpanSeconds"], 0.21)

    def test_parallel_callbacks_sorted_and_reset(self):
        runs = analyze("metal-present", [(1.5, 14), (1, 13), (2, 15), (3, 1), (4, 13), (5, 14)])
        self.assertEqual([r["distinctFrames"] for r in runs], [3, 2])
        self.assertEqual([r["distinctFramesPerSecond"] for r in runs], [2, 1])

    def test_static_frame_is_not_a_rate(self):
        self.assertIsNone(analyze("video", [(0, 42), (0.5, 42)])[0]["distinctFramesPerSecond"])
        self.assertEqual(analyze("metal-present", []), [])

    def test_generator_rejects_unknown_revision(self):
        with self.assertRaises(ValueError):
            instrument("/* unrecognized source */")
        with self.assertRaises(ValueError):
            instrument("wb_probe_enabled()")

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg not installed")
    def test_video_preserves_timestamps_and_ignores_duplicates(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "probe.mkv"
            with subprocess.Popen([
                "ffmpeg", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
                "-video_size", "640x360", "-framerate", "50", "-i", "pipe:0",
                "-vf", "scale=960:540,pad=960:572:0:32", "-pix_fmt", "yuv420p", "-c:v", "ffv1",
                str(path),
            ], stdin=subprocess.PIPE) as encoder:
                for i in range(48):
                    pixels = row(1 + i // 2)
                    encoder.stdin.write(bytes(640 * 3 * 136) + pixels * 88 + bytes(640 * 3 * 136))
                encoder.stdin.close()
                self.assertEqual(encoder.wait(), 0)
            report = read_video(path, "640x360", "960:540:0:32")
            self.assertEqual(report["matchedSamples"], 48)
            self.assertEqual(report["runs"][0]["distinctFrames"], 12)
            self.assertEqual(report["runs"][0]["distinctFramesPerSecond"], 25)

    def test_separate_unsupported_mode(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "qemu.log"
            path.write_text(
                "VM unrelated output\nWBFRAMEv1 mode egl-unmeasured\n"
                "WBFRAMEv1 cocoa-draw 1.100000000 13\nWBFRAMEv1 metal-present 1.200000000 14\n",
                encoding="utf-8",
            )
            result = read_log(path)
            self.assertIn("egl-unmeasured", result["modes"])
            self.assertEqual({run["source"] for run in result["runs"]}, {"metal-present", "cocoa-draw"})


if __name__ == "__main__":
    unittest.main()
