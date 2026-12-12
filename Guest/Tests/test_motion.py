import unittest

from motion import distribution, summarize


class MotionMetricsTests(unittest.TestCase):
    def setUp(self):
        self.data = {
            "width": 1920, "height": 1080, "elapsedMs": 1000.0,
            "dispatchMs": [1.0] * 50, "inputToFlushMs": [19.5] * 50, "cycleMs": [20.0] * 50,
            "composed": [200, 260], "displayed": [50, 86], "dropped": [1, 3], "missed": [0, 0]
        }

    def test_counter_delta_not_move_count(self):
        result = summarize(self.data)
        self.assertEqual(result["moveCyclesPerSecond"], 50)
        self.assertEqual(result["guestDwmCompositionsPerSecond"], 60)
        self.assertEqual(result["guestDwmDisplayedPerSecond"], 36)

    def test_unavailable_and_reset_counters(self):
        for pair in [[0, 0], [512, 512], [100, 2]]:
            self.data["displayed"] = pair
            self.assertIsNone(summarize(self.data)["guestDwmDisplayedPerSecond"])

    def test_tail_latency(self):
        result = distribution(list(range(100, 0, -1)))
        self.assertEqual(result, {"p50": 50.5, "p95": 95, "max": 100})

    def test_incomplete_measurement_fails(self):
        self.data["dispatchMs"].pop()
        with self.assertRaises(ValueError):
            summarize(self.data)
        for sample in [[], [float("nan")], [-1]]:
            with self.assertRaises(ValueError):
                distribution(sample)


if __name__ == "__main__":
    unittest.main()
