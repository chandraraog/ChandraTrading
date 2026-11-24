"""Exact-bar cyclic reference selection and close/retest decisions.

Point timestamps are MT5 chart time. A is bar zero; B is the first cycle.
"""
import pandas as pd


def cycle_reference(frame, origin, interval):
    """Return the latest completed cycle candle; fail closed on missing origin."""
    bars = frame[frame["time"] >= pd.Timestamp(origin)].sort_values("time").drop_duplicates("time")
    if bars.empty or pd.Timestamp(bars.iloc[0]["time"]) != pd.Timestamp(origin):
        return None, None
    index = len(bars) - 1
    cycle = index // interval
    if cycle == 0:
        return None, index
    row = bars.iloc[cycle * interval]
    return {"number": cycle, "time": str(row["time"]),
            "high": float(row["high"]), "low": float(row["low"])}, index


def origin_distance(frame, point_a, point_b):
    bars = frame.sort_values("time").drop_duplicates("time").reset_index(drop=True)
    a = bars.index[bars["time"] == pd.Timestamp(point_a)]
    b = bars.index[bars["time"] == pd.Timestamp(point_b)]
    if len(a) != 1 or len(b) != 1 or b[0] <= a[0]:
        return None
    return int(b[0] - a[0])


def confirmed_side(close, high, low):
    return 1 if close > high else -1 if close < low else 0


def retest_touched(side, previous, bid, ask, high, low):
    if previous is None:
        return False
    return previous > high >= ask if side == 1 else previous < low <= bid
