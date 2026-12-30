"""Offline tests for interval weighting, coverage and sensor validation."""
import unittest
from energy import stats

N = 1_000_000_000
M = 1 << 20
usage = [f"0,{10*M},0,0,0,0,0,0", f"{N},{12*M},0,0,{N},{N},0,0",
         f"{3*N},{16*M},0,0,{2*N},{5*N},0,0"]
power = [f"0,{N},1,2,,1,2,", f"{N},{3*N},6,8,,3,4,"]


class Energy(unittest.TestCase):
    def test_fractional_boundaries(self):
        # Keep 0.5 seconds from the first interval and one from the next.
        s = stats(usage, power, N//2, 2*N)
        self.assertAlmostEqual(s["cpu_pct"], 100/1.5)
        self.assertAlmostEqual(s["phys_mib"], 12.5)
        self.assertAlmostEqual(s["process_w"], 2.5/1.5)
        self.assertAlmostEqual(s["cpu_w"], 3.5/1.5)
        self.assertAlmostEqual(s["gpu_w"], 5/1.5)
        self.assertIsNone(s["ane_w"])
        self.assertEqual(s["ane_coverage"], 0)
        self.assertEqual(s["usage_coverage"], 1)

    def test_gaps_are_not_zero_watts(self):
        s = stats([], power[1:], 0, 3*N)
        self.assertAlmostEqual(s["power_coverage"], 2/3)
        self.assertEqual(s["cpu_w"], 3)
        self.assertIsNone(s["process_w"])

    def test_bad_samples(self):
        for data in [power + power, [f"0,{N},1,2,,1,2000,"]]:
            with self.assertRaises(ValueError):
                stats(usage, data, 0, 3*N)
        with self.assertRaises(ValueError):
            stats(usage[::-1], power, 0, 3*N)


if __name__ == "__main__":
    unittest.main()
