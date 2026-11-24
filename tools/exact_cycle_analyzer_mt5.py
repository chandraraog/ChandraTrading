from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import pandas as pd
import MetaTrader5 as mt5

# ============================================================
# SYMBOL & TIMEFRAME MAPPING
# ============================================================
DEFAULT_RESOLUTION = "3"

RESOLUTION_MINUTES = {
    "1": 1,
    "3": 3,
    "5": 5,
    "15": 15,
    "30": 30,
    "60": 60,
}

AB_CYCLE_BARS = 42
BC_CYCLE_BARS = 21

TPS_PRICE_TOLERANCE_PCT = 0.0015
TPS_LOOKBACK_CYCLES = 3

REPORT_FILE = Path(__file__).with_name("exact_cycle_report_mt5.txt")


@dataclass
class SwingPoint:
    index: int
    datetime: datetime
    price: float
    type: str  # "HH" or "LL"


@dataclass
class CycleStructure:
    seq_type: str
    node_A: SwingPoint
    node_B: SwingPoint
    node_C: SwingPoint
    target_indices: Dict[str, List[int]]


def resolve_symbol(symbol_input: str) -> str:
    requested = symbol_input.strip()
    symbols = mt5.symbols_get()
    if symbols is None:
        raise RuntimeError(f"MT5 symbol lookup failed: {mt5.last_error()}")
    exact = [x.name for x in symbols if x.name.lower() == requested.lower()]
    candidates = exact or [x.name for x in symbols if x.name.lower().startswith(requested.lower())]
    if len(candidates) != 1:
        raise ValueError(f"Specify the exact broker symbol. Matches for {requested}: {candidates}")
    symbol = candidates[0]
    if not mt5.symbol_select(symbol, True):
        raise RuntimeError(f"Cannot select {symbol} in Market Watch")
    return symbol


def fetch_history(symbol: str, start_date: str, end_date: str, resolution: str) -> pd.DataFrame:
    start = datetime.fromisoformat(start_date).replace(tzinfo=timezone.utc)
    end = datetime.fromisoformat(end_date).replace(tzinfo=timezone.utc) + timedelta(days=1)
    now = datetime.now(timezone.utc)
    tf = getattr(mt5, "TIMEFRAME_H1" if resolution == "60" else "TIMEFRAME_M" + resolution)
    rates = mt5.copy_rates_range(symbol, tf, start, min(end, now))
    if rates is None or len(rates) == 0:
        raise RuntimeError(f"No MT5 history for {symbol}: {mt5.last_error()}. Load chart history and check Max bars in chart.")
    df = pd.DataFrame(rates).rename(columns={"time": "timestamp", "tick_volume": "volume"})
    # UTC throughout; exclude the still-forming candle.
    df = df[(df.timestamp >= start.timestamp()) &
            (df.timestamp + RESOLUTION_MINUTES[resolution] * 60 <= min(end, now).timestamp())].copy()
    df["datetime"] = pd.to_datetime(df["timestamp"], unit="s", utc=True).dt.tz_localize(None)
    df = df.sort_values("datetime").drop_duplicates("datetime").reset_index(drop=True)
    if df.empty:
        raise RuntimeError("No completed candles in the requested range")
    return df


# ============================================================
# SWING DETECTOR & CYCLE PROJECTIONS
# ============================================================
def find_exact_swings(df: pd.DataFrame, window: int = 3) -> List[SwingPoint]:
    swings: List[SwingPoint] = []
    highs = df["high"].values
    lows = df["low"].values
    dates = df["datetime"].values

    for i in range(window, len(df) - window):
        left_highs = highs[i - window : i]
        right_highs = highs[i + 1 : i + window + 1]
        left_lows = lows[i - window : i]
        right_lows = lows[i + 1 : i + window + 1]

        if highs[i] > left_highs.max() and highs[i] > right_highs.max():
            swings.append(
                SwingPoint(
                    index=i,
                    datetime=pd.Timestamp(dates[i]).to_pydatetime(),
                    price=float(highs[i]),
                    type="HH",
                )
            )
        elif lows[i] < left_lows.min() and lows[i] < right_lows.min():
            swings.append(
                SwingPoint(
                    index=i,
                    datetime=pd.Timestamp(dates[i]).to_pydatetime(),
                    price=float(lows[i]),
                    type="LL",
                )
            )

    return swings


def build_projections(a_idx: int, b_idx: int, c_idx: int, count: int = 10) -> Dict[str, List[int]]:
    len_ab = b_idx - a_idx
    len_bc = c_idx - b_idx
    len_ac = c_idx - a_idx

    ab = [a_idx + n * len_ab for n in range(1, count + 1)]
    bc = [b_idx + n * len_bc for n in range(1, count + 1)]
    ac = [a_idx + n * len_ac for n in range(1, count + 1)]

    return {"AB": ab, "BC": bc, "AC": ac}


def locate_origin_nodes(
    df: pd.DataFrame, origin_a: Optional[str], origin_b: Optional[str], origin_c: Optional[str]
) -> Tuple[Optional[SwingPoint], Optional[SwingPoint], Optional[SwingPoint]]:
    nodes = {}
    for key, time_str in [("A", origin_a), ("B", origin_b), ("C", origin_c)]:
        if not time_str:
            nodes[key] = None
            continue
        try:
            dt = datetime.strptime(time_str, "%Y-%m-%d %H:%M")
        except ValueError:
            print(f"Error: Invalid date format '{time_str}'. Use 'YYYY-MM-DD HH:MM'")
            nodes[key] = None
            continue

        matched = df[df["datetime"] == dt]
        if not matched.empty:
            idx = int(matched.index[0])
            row = matched.iloc[0]
            p_type = "HH" if key in ["A", "C"] else "LL"
            price = float(row["high"]) if p_type == "HH" else float(row["low"])
            nodes[key] = SwingPoint(index=idx, datetime=dt, price=price, type=p_type)
        else:
            print(f"Warning: Origin Point {key} ({time_str}) not found in fetched history.")
            nodes[key] = None

    return nodes["A"], nodes["B"], nodes["C"]


def detect_exact_cycles(
    df: pd.DataFrame,
    swings: List[SwingPoint],
    ab_target: int = AB_CYCLE_BARS,
    bc_target: int = BC_CYCLE_BARS,
) -> List[CycleStructure]:
    cycles = []
    swing_map = {s.index: s for s in swings}

    for pA in swings:
        a_idx = pA.index
        b_idx = a_idx + ab_target
        c_idx = b_idx + bc_target

        if c_idx >= len(df):
            continue

        pB = swing_map.get(b_idx)
        pC = swing_map.get(c_idx)

        if not pB or not pC:
            continue

        ab_slice = df.iloc[a_idx : b_idx + 1]
        bc_slice = df.iloc[b_idx : c_idx + 1]

        if pA.type == "LL" and pB.type == "HH" and pC.type == "LL":
            if ab_slice["high"].max() == pB.price and bc_slice["low"].min() == pC.price:
                projections = build_projections(a_idx, b_idx, c_idx)
                cycles.append(
                    CycleStructure(
                        seq_type="LL -> HH (42b) -> LL (21b)",
                        node_A=pA,
                        node_B=pB,
                        node_C=pC,
                        target_indices=projections,
                    )
                )

        elif pA.type == "HH" and pB.type == "LL" and pC.type == "HH":
            if ab_slice["low"].min() == pB.price and bc_slice["high"].max() == pC.price:
                projections = build_projections(a_idx, b_idx, c_idx)
                cycles.append(
                    CycleStructure(
                        seq_type="HH -> LL (42b) -> HH (21b)",
                        node_A=pA,
                        node_B=pB,
                        node_C=pC,
                        target_indices=projections,
                    )
                )

    return cycles


# ============================================================
# TIME-PRICE SQUARING (TPS) & CONVERGENCE
# ============================================================
def check_time_price_squaring(
    candle_row: pd.Series, past_cycles: List[CycleStructure]
) -> Tuple[bool, str]:
    h = float(candle_row["high"])
    l = float(candle_row["low"])

    for cyc in past_cycles:
        for node, name in [(cyc.node_A, "Node A"), (cyc.node_B, "Node B"), (cyc.node_C, "Node C")]:
            if abs(h - node.price) / node.price <= TPS_PRICE_TOLERANCE_PCT or abs(l - node.price) / node.price <= TPS_PRICE_TOLERANCE_PCT:
                return True, f"TPS Level ({name} @ {node.price:.2f})"

        range_min = min(cyc.node_A.price, cyc.node_B.price, cyc.node_C.price)
        range_max = max(cyc.node_A.price, cyc.node_B.price, cyc.node_C.price)

        if (range_min <= h <= range_max) or (range_min <= l <= range_max):
            return True, f"TPS Range Squared [{range_min:.2f} - {range_max:.2f}]"

    return False, ""


def analyze_upcoming_events(
    df: pd.DataFrame, cycles: List[CycleStructure]
) -> List[dict]:
    active_cycles = cycles[-TPS_LOOKBACK_CYCLES:]

    point_map: Dict[int, List[str]] = {}
    for cyc in active_cycles:
        for tag, idxs in cyc.target_indices.items():
            for idx in idxs:
                point_map.setdefault(idx, []).append(tag)

    events = []
    for idx in sorted(point_map.keys()):
        tags = point_map[idx]
        cnt = len(tags)

        if cnt >= 3:
            kind = "MOTHER CANDLE (3 Cycles Converged)"
        elif cnt == 2:
            kind = "CONVERGENCE (2 Cycles Converged)"
        else:
            kind = "SINGLE CYCLE TARGET"

        tps_active = False
        tps_info = ""
        if 0 <= idx < len(df):
            tps_active, tps_info = check_time_price_squaring(df.iloc[idx], active_cycles)

        full_kind = f"{kind} + {tps_info}" if tps_active else kind

        events.append(
            {
                "bar_index": idx,
                "count": cnt,
                "tags": tags,
                "kind": full_kind,
                "is_mother": cnt >= 3,
                "is_convergence": cnt == 2,
                "is_tps": tps_active,
            }
        )

    return events


def future_time_from_bar_index(
    df: pd.DataFrame, target_index: int, resolution: str
) -> Optional[datetime]:
    if target_index < 0:
        return None
    if target_index < len(df):
        return df.iloc[target_index]["datetime"].to_pydatetime()

    last_time = df.iloc[-1]["datetime"].to_pydatetime()
    extra_bars = target_index - (len(df) - 1)

    # Approximate weekday bar slots, not an exchange session calendar.
    step = timedelta(minutes=RESOLUTION_MINUTES[resolution])
    projected = last_time
    while extra_bars > 0:
        projected += step
        if projected.weekday() < 5:
            extra_bars -= 1
    return projected


# ============================================================
# MAIN EXECUTION ROUTINE
# ============================================================
def run_cycle_analysis(
    symbol_raw: str,
    days_back: int = 90,
    resolution: str = DEFAULT_RESOLUTION,
    origin_a: Optional[str] = None,
    origin_b: Optional[str] = None,
    origin_c: Optional[str] = None,
):
    if days_back <= 0:
        raise ValueError("days-back must be positive")
    if resolution not in RESOLUTION_MINUTES:
        raise ValueError("Unsupported timeframe")
    if any((origin_a, origin_b, origin_c)) and not all((origin_a, origin_b, origin_c)):
        raise ValueError("Supply all three origin timestamps, or none")
    mt5_symbol = resolve_symbol(symbol_raw)
    today = datetime.now(timezone.utc).date()
    start_date = today - timedelta(days=days_back)

    print(f"Fetching {resolution}-minute historical candles for [{mt5_symbol}]...")
    df = fetch_history(mt5_symbol, start_date.isoformat(), today.isoformat(), resolution)

    print(f"Loaded {len(df)} completed bars: {df.datetime.iloc[0]} to {df.datetime.iloc[-1]} UTC")
    cycles: List[CycleStructure] = []

    if origin_a and origin_b and origin_c:
        print("Manual Origin Mode active. Locating specified A, B, C nodes...")
        nA, nB, nC = locate_origin_nodes(df, origin_a, origin_b, origin_c)
        if nA and nB and nC:
            projections = build_projections(nA.index, nB.index, nC.index)
            manual_cycle = CycleStructure(
                seq_type=f"MANUAL ORIGIN CYCLE ({origin_a} -> {origin_b} -> {origin_c})",
                node_A=nA,
                node_B=nB,
                node_C=nC,
                target_indices=projections,
            )
            cycles.append(manual_cycle)
        else:
            print("Error: Failed to construct manual origin cycle. Reverting to auto-detection...")

    if not cycles:
        print("Extracting exact OHLC swing points...")
        swings = find_exact_swings(df, window=3)
        print("Calculating 42-bar AB / 21-bar BC exact cycles...")
        cycles = detect_exact_cycles(df, swings, ab_target=AB_CYCLE_BARS, bc_target=BC_CYCLE_BARS)

    print("Analyzing Convergences, Mother Candles & Time-Price Squaring...")
    events = analyze_upcoming_events(df, cycles)

    report_lines = [
        "=" * 100,
        f"ADVANCED CYCLE REPORT ({mt5_symbol}) — TIMEFRAME: {resolution}M",
        "=" * 100,
        f"Symbol                 : {mt5_symbol}",
        f"Resolution             : {resolution} Minute(s)",
        "All timestamps: UTC (manual origins must also be UTC).",
        "Future times are estimates: weekday slots only; broker breaks, holidays and Sunday opening are not modeled.",
        "Swing confirmation requires 3 later completed bars; projections are analysis, not entry orders.",
        f"Active Origin Cycles   : {len(cycles)}",
        "-" * 100,
        "ACTIVE ORIGIN CYCLES",
        "-" * 100,
    ]

    for idx, cyc in enumerate(cycles[-TPS_LOOKBACK_CYCLES:], 1):
        nA, nB, nC = cyc.node_A, cyc.node_B, cyc.node_C
        report_lines.append(
            f"Origin Cycle {idx:02d}: [{cyc.seq_type}]\n"
            f"  - Point A ({nA.type}): {nA.price:.2f} at {nA.datetime:%d-%b-%Y %H:%M} (Bar {nA.index})\n"
            f"  - Point B ({nB.type}): {nB.price:.2f} at {nB.datetime:%d-%b-%Y %H:%M} (Bar {nB.index} | +{nB.index - nA.index}b)\n"
            f"  - Point C ({nC.type}): {nC.price:.2f} at {nC.datetime:%d-%b-%Y %H:%M} (Bar {nC.index} | +{nC.index - nB.index}b)"
        )
        report_lines.append("-" * 100)

    report_lines.extend(
        [
            "",
            "UPCOMING FUTURE CYCLES & CONVERGENCE EVENTS",
            "-" * 100,
        ]
    )

    events = [event for event in events if event["bar_index"] >= len(df)]
    if not events:
        report_lines.append("No upcoming cycle events detected.")
    else:
        for idx, evt in enumerate(events[:25], 1):
            bar_idx = evt["bar_index"]
            evt_dt = future_time_from_bar_index(df, bar_idx, resolution)
            dt_str = evt_dt.strftime("%d-%b-%Y %H:%M") if evt_dt else "N/A"
            tags_str = "+".join(evt["tags"])

            report_lines.append(
                f"{idx:02d}. Bar {bar_idx} ({dt_str}) | Event: {evt['kind']:<45} | Lines: {tags_str}"
            )

    report_content = "\n".join(report_lines) + "\n"
    REPORT_FILE.write_text(report_content, encoding="utf-8")

    print("\n" + report_content)
    print(f"Report saved to: {REPORT_FILE}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Exact OHLC Swing Cycle Analysis")
    parser.add_argument("-s", "--symbol", type=str, default="XAUUSD", help="Target symbol")
    parser.add_argument("--days-back", type=int, default=90, help="Historical lookback days")
    parser.add_argument(
        "--tf",
        type=str,
        default="3",
        choices=["1", "3", "5", "15", "30", "60"],
        help="Timeframe resolution in minutes",
    )

    parser.add_argument("--origin-a", type=str, default=None, help="Origin A timestamp 'YYYY-MM-DD HH:MM'")
    parser.add_argument("--origin-b", type=str, default=None, help="Origin B timestamp 'YYYY-MM-DD HH:MM'")
    parser.add_argument("--origin-c", type=str, default=None, help="Origin C timestamp 'YYYY-MM-DD HH:MM'")

    args = parser.parse_args()

    if not mt5.initialize():
        raise SystemExit(f"MT5 initialize failed: {mt5.last_error()}")
    try:
        run_cycle_analysis(
        symbol_raw=args.symbol,
        days_back=args.days_back,
        resolution=args.tf,
        origin_a=args.origin_a,
        origin_b=args.origin_b,
        origin_c=args.origin_c,
    )
    finally:
        mt5.shutdown()
