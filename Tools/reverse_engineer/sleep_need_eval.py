#!/usr/bin/env python3
"""Held-out check of the NOOP sleep-target weights (SleepNeed model 3, #107) against an imported WHOOP export.

Read-only on a SQLite-backup COPY:  python3 -I sleep_need_eval.py copy.sqlite
Prints aggregates only. The reference is WHOOP's own reported need: agreement with a vendor estimate, not a health
outcome. Days are split by time (60 % fit period, 40 % held out); the constants below were chosen on the first part.
"""
import datetime as dt
import sqlite3
import sys

BASE, PER_STRAIN2, EX_CAP, SHARE, CATCHUP_CAP, MIN_NIGHTS = 450, 0.167, 70, 0.5, 90, 5
V1 = dict(per_strain2=0, share=1, cap=30, surplus=60, min_nights=7)
V3 = dict(per_strain2=PER_STRAIN2, share=SHARE, cap=CATCHUP_CAP, surplus=CATCHUP_CAP, min_nights=MIN_NIGHTS)


def back(day, n=1):
    return (dt.date.fromisoformat(day) - dt.timedelta(n)).isoformat()


def exertion(strain, k):
    return 0 if strain is None else min(EX_CAP, k * strain * strain)


def target(day, rows, per_strain2, share, cap, surplus, min_nights):
    """Target set the evening before `day`'s wake, from earlier days only. Returns (minutes, tracked nights)."""
    balance, nights = 0.0, 0
    for i in range(7, 0, -1):
        d = back(day, i)
        asleep = rows.get(d, {}).get("asleep")
        if not asleep:
            continue
        nights += 1
        need = BASE + exertion(rows.get(back(d), {}).get("strain"), per_strain2)
        balance = max(0, balance + max(-surplus, need - asleep))
    catch_up = min(cap, share * balance) if nights >= min_nights else 0
    return BASE + exertion(rows.get(back(day), {}).get("strain"), per_strain2) + catch_up, nights


def mae_bias(days, rows, params):
    e = [target(d, rows, **params)[0] - rows[d]["need"] for d in days]
    return (sum(map(abs, e)) / len(e), sum(e) / len(e)) if e else (float("nan"),) * 2


def load(path, device="my-whoop"):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = {}
    for key, name in (("sleep_need_min", "need"), ("sleep_total_min", "asleep")):
        for d, v in db.execute("SELECT day, value FROM metricSeries WHERE deviceId=? AND key=?", (device, key)):
            rows.setdefault(d, {})[name] = v
    for d, s in db.execute("SELECT day, strain FROM dailyMetric WHERE deviceId=?", (device,)):
        rows.setdefault(d, {})["strain"] = s
    return rows


def main(path):
    rows = load(path)
    days = sorted(d for d, r in rows.items() if r.get("need") and r.get("asleep")
                  and rows.get(back(d), {}).get("strain") is not None and target(d, rows, **V3)[1] >= 5)
    cut = int(len(days) * 0.6)
    fit, held = days[:cut], days[cut:]
    print(f"days: {len(fit)} fit, {len(held)} held out")
    for name, p in (("v1 fixed baseline + 30", V1), ("v3", V3), ("v3 without exertion", dict(V3, per_strain2=0)),
                    ("v3 with the old catch-up", dict(V1, per_strain2=PER_STRAIN2))):
        print("%-26s fit MAE %5.1f bias %+6.1f | held out MAE %5.1f bias %+6.1f" % (name, *mae_bias(fit, rows, p), *mae_bias(held, rows, p)))


if __name__ == "__main__":
    main(sys.argv[1])
