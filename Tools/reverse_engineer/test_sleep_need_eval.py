import unittest
import sleep_need_eval as e


class SleepNeedEvalTests(unittest.TestCase):
    def rows(self, last, strain):
        days = [e.back("2026-01-10", i) for i in range(8, 0, -1)]
        r = {d: {"asleep": 450, "strain": 0} for d in days}
        r[days[-1]] = {"asleep": last, "strain": strain}
        return r

    def test_strain_and_sleep_loss_raise_the_target(self):
        t = lambda last, s: e.target("2026-01-10", self.rows(last, s), **e.V3)[0]
        self.assertEqual(t(450, 0), 450)
        self.assertLess(t(400, 5), t(400, 15))
        self.assertLess(t(400, 5), t(350, 5))
        self.assertEqual(t(100, 21), 450 + 70 + 90)

    def test_uses_only_earlier_days(self):
        r = self.rows(400, 10)
        before = e.target("2026-01-10", r, **e.V3)
        r["2026-01-10"] = {"asleep": 1, "strain": 21}
        self.assertEqual(before, e.target("2026-01-10", r, **e.V3))


if __name__ == "__main__":
    unittest.main()
