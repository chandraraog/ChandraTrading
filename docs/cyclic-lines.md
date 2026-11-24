# Cyclic Lines

Select **Cyclic Lines** and enter the instrument, lot size, cycle timeframe,
Point A, Point B, and daily end time. All timestamps use the **MT5 chart clock**.
A and B must exactly match candle opening timestamps on the selected timeframe;
B must be later than A. Neither point is rounded to a nearby candle.

A is bar zero. The number of actual bars between A and B is the cycle interval.
For example, if B is 144 bars after A, reference candles occur at indices
144, 288, 432, and so on. Market closures do not count as bars. B and every later
reference candle must close before its high/low can be used. Missing history or
an unfinished B candle blocks entries with a status message.

## Trading rules

- Flat: a close above the active high arms BUY; a close below the low arms SELL.
  A subsequent live retest enters, with the opposite reference level as fixed SL.
- A new cycle candle updates the reference levels without closing the position
  or changing its existing SL.
- An existing BUY continues after BO plus retest, updating its SL to the new low.
  An existing SELL continues after BD plus retest, updating its SL to the new high.
  Continuation does not add another position. The SL is set to the new reference
  even if that is farther from price than the previous SL.
- An opposite breakout close first closes the existing position. Only after
  confirmed closure can a subsequent retest enter the opposite direction.
- SL is touch-based. Live entries include a broker SL. Paper exits use the current
  observed quote, rather than assuming a guaranteed fill at the SL price.
- No points target. Daily end time closes only Cyclic Lines positions and blocks
  new entries for the remainder of that MT5 chart day. If the bot stays running,
  it can trade again the next day using the same A/B anchor and latest cycle.

The bot samples quotes; a retest requires a fresh observed crossing after
confirmation or restart. It does not backfill trades for missed historical
retests. Rejected exits remain pending and block reversal entries. Rejected SL
updates are retried, with the previous broker SL remaining active.

State is saved in the existing runtime journal. A restart restores the cycle
state, but clears the last quote to avoid inferring a crossing across downtime.
App-managed cycle exits and daily cutoff require the server to be running and
MT5 data to be available; broker SL remains separate.

The monitor shows the computed A-to-B interval, cycle number, levels, and current
action. Live Signals and Trade Logs have separate Cyclic Lines sections. This
strategy does not enable the example Pine script's TPS or skip-cycle features.
