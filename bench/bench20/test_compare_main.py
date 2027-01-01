"""Check warning thresholds with deterministic paired measurements."""

import unittest

from compare_main import measure, paired_times, slowdown


class PerformanceWarnings(unittest.TestCase):
    def test_repeated_slowdown(self):
        base = [100, 200] * 6
        self.assertEqual(slowdown(base, [115, 230] * 6), (15, True))
        self.assertEqual(slowdown(base, [110, 220] * 6), (10, False))
        self.assertEqual(slowdown(base, [80, 160] * 6), (-20, False))

    def test_noise(self):
        base = [100] * 12
        for samples in ([100] * 11 + [900], [125] * 6 + [100] * 6,
                        ([125] * 4 + [95] * 2) * 2):
            self.assertFalse(slowdown(base, samples)[1])
        with self.assertRaises(ValueError):
            slowdown(base, [110] * 11)

    def test_zero_baseline(self):
        self.assertEqual(slowdown([0, 1] * 6, [2, 2] * 6), (None, False))
        self.assertEqual(slowdown([0] * 12, [0] * 12), (None, False))
        self.assertEqual(slowdown([1] * 12, [0] * 12), (-100, False))
        with self.assertRaises(ValueError):
            slowdown([0, 1], [1])

    def test_each_launch_counts_once(self):
        n = measure.SAMPLES
        row = {"timings_ms": {"hello-check": [7, 8]},
               "kernels_ms": {"a": [900] + [1] * (n - 1) + [2] * n,
                              "b": [3] * n + [4] * n}}
        self.assertEqual(paired_times(row), {"hello-check": [7, 8], "All kernels": [4, 6],
                                             "a": [1, 2], "b": [3, 4]})


if __name__ == "__main__":
    unittest.main()
