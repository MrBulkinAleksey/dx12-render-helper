import unittest
from compare_dxr import windows

START = "[helper] DXR GPU (300 frames avg): total 6.61 ms (trace 2.71, fill 0.13, temporal 0.32)"
SIZE = "DXR GPU window: median 6.22 ms, width 1280-1600, height 720-900, async probes 300 frames"
TAIL = "DXR GPU p95 8.00 ms p99 9.10 ms, target 10.00 ms, pressure 0.220"


class TimingTest(unittest.TestCase):
    def test_interleaving_and_incomplete_windows(self):
        rows = list(windows([TAIL, START, TAIL, START, SIZE, START, SIZE,
                             "DXR compute GPU avg ms: probes 7.250 (300 samples)", TAIL, START]))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0], dict(frames=300, trace=2.71, fill=0.13, p50=6.22,
                                       size=(1280, 1600, 720, 900), p95=8, p99=9.1, target=10, pressure=.22))

    def test_optional_stages(self):
        first, second = windows([START, "DXR resolve GPU avg ms: join and setup 0.105, dispatch 0.51",
                                 "DXR surface GPU avg ms: diffuse hits 1.0, sun 0.30, local 0.42",
                                 SIZE, TAIL, START, SIZE, TAIL])
        self.assertEqual((first["join"], first["sun"], first["local"]), (.105, .3, .42))
        self.assertNotIn("join", second)


if __name__ == "__main__":
    unittest.main()
