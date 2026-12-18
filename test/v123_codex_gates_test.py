import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from v123_gates import benchmark_ms, compare


class GateTest(unittest.TestCase):
    def setUp(self):
        self.base = dict(device_class="test", scenario="10k", refresh_hz=120,
                         cold_ms=list(range(1, 21)), late_percent=[1, 1, 1],
                         settled_mib=[100, 101, 105, 109, 110])

    def test_boundaries(self):
        result = compare(self.base, self.base)
        self.assertTrue(result["passed"])
        self.assertEqual(result["values"]["cold_p95_ms"], 19)
        self.assertEqual(result["values"]["cold_median_ms"], 10.5)

    def test_regression_and_failures(self):
        for change in (dict(late_percent=[0, 0, 1.01]), dict(settled_mib=[100] * 4 + [111])):
            result = compare(self.base, self.base | change)
            self.assertFalse(result["passed"])
            self.assertTrue(result["regressions"])

    def test_bad_samples(self):
        for change in (dict(scenario="other"), dict(cold_ms=[0] * 20),
                       dict(refresh_hz=60), dict(late_percent=[1, 2]),
                       dict(settled_mib=[float("nan")] * 5)):
            with self.assertRaises(ValueError):
                compare(self.base, self.base | change)

    def test_benchmark(self):
        prefix = "[N-33-BENCH] 10,000 photos analyze median="
        self.assertEqual(benchmark_ms(prefix + "12.5ms"), 12.5)
        for bad in ("", prefix + "25ms", prefix + "nanms"):
            with self.assertRaises(ValueError):
                benchmark_ms(bad)


if __name__ == "__main__":
    unittest.main()
