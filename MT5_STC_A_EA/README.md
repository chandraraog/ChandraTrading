# TimeCandle EA for MT5

Standalone MetaTrader 5 Expert Advisor for Significant Time Candle A. The customer-facing EA name is TimeCandle EA; the strategy and offline signed-license behavior remain STC A based.

## Defaults and inputs

The EA defaults to the chart symbol, M1, 0.01 lot, Retest entry, 04:00 start, 23:00 end, a session target of 10, a maximum of 3 stop-loss exits, and daily repeat. All inputs can be changed in the EA Inputs tab. Start and end use broker/server time; the signal candle must open exactly at the configured start time and is read after it closes.

- `InpTradeSymbol`: blank uses the chart symbol (`Symbol (blank = chart)`).
- `InpSignalTimeframe`: timeframe used for the timing and confirmation candles (`Candle timeframe`).
- `InpStartTime`, `InpEndTime`: `HH:MM`, broker/server time (`Start time (broker time)`, `End time (broker time)`).
- `InpLotSize`: desired lot size, adjusted to the broker's allowed volume step.
- `InpEntryMode`: `Retest` or `Direct`.
- `InpMaxCandleRange`: maximum timing-candle range in price units; `0` disables this filter (`Max candle range (0 = off)`).
- `InpTargetPoints`: session target in price units; default `10`; `0` disables it (`Target (price units; 0 = off)`).
- `InpMaxSLsAllowed`: stop-loss exit limit per broker calendar day; default `3`; `0` means no limit (`Max SLs (0 = unlimited)`).
- `InpRepeatDaily`: reset levels and counters for each new broker day (`Repeat daily`).
- `InpMagicNumber`: identifies this EA's trades and stored state (`Trade ID`).
- `InpDeviationPoints`: allowed execution deviation in broker points (`Max deviation (points)`).
- `InpTelegramConfigFile`: optional config filename in the active MT5 terminal's `MQL5\Files` folder (`Telegram config file`). Leave the file absent or its credentials blank to disable Telegram alerts.

### Optional Telegram alerts

The EA sends a Telegram message when the session target is reached and when the configured maximum stop-loss count is reached. It reads the same credential names used by the dashboard from a plain text config file in the terminal's `MQL5\Files` folder:

```ini
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
```

Fill both values to enable alerts. If the file is missing or either value is blank, alerts are disabled. Invalid bot/chat values and request failures are ignored without interrupting trading. Keep the file private because it contains the bot token. Restart the EA after editing the file.

To allow MT5 to contact Telegram, add `https://api.telegram.org` under **Tools → Options → Expert Advisors → Allow WebRequest for listed URL**. This is a terminal-level permission; the EA cannot enable it itself. If the URL is not allowed, alerts are silently skipped.

The EA places the timing candle's opposite boundary as the broker-side stop-loss. It counts only stop-loss exits matching this EA's symbol and magic number, and stores the daily state in MT5 terminal global variables so it survives terminal restarts. It manages only positions with its own symbol and magic number.

If the start time or signal timeframe changes, the EA clears the old candle levels and reads the configured timing candle from that broker day's history. The timing candle must have closed before its High/Low values can be used.

The offline account license is checked when the EA runs on a live MT5 chart. Strategy Tester runs skip this check because MQL5 Cloud agents prohibit DLL calls; this bypass applies only inside the Strategy Tester.

## Create a license

An issuer private key is needed to sign customer licenses. The EA contains only the matching public key. Keep `keys/issuer_private.pem` private and backed up securely; it is ignored by this project's Git rules. Do not send that file to customers.

Install Python's `cryptography` package on the issuer computer, then run from this project folder:

```powershell
python -m pip install cryptography
python tools/issue_license.py --license-id customer-001 --customer "Customer Name" --account 12345678 --server "Broker-Live" --expires 2027-12-31 --out STC_A.lic
```

Use the exact login and server shown in MT5's account details. Copy the resulting `STC_A.lic` into the terminal's data folder at `MQL5\Files\STC_A.lic`. The license is checked offline and is bound to that login, server, and expiry date.

## Compile and install

1. In MT5, choose **File → Open Data Folder**.
2. Open `MQL5\Experts`. Create a folder such as `TimeCandle EA`.
3. Copy `TimeCandle EA.mq5` and `LicenseGate.mqh` into that folder, keeping them together.
4. Open `TimeCandle EA.mq5` in MetaEditor and press **F7** to compile. The compiled `TimeCandle EA.ex5` appears beside the source.
5. Copy the generated `.ex5` into the same Experts folder if MetaEditor compiled elsewhere, then in MT5 right-click **Navigator → Expert Advisors → Refresh**.
6. Put the license at `MQL5\Files\STC_A.lic`, open the desired symbol chart, attach **TimeCandle EA**, set Inputs, and enable **Algo Trading**.
7. In the EA's Common tab, enable **Allow DLL imports**. The EA uses Windows CryptoAPI to verify its offline RSA signature. If DLL imports are disabled, the EA will not initialize.

Use a demo account first. Confirm that the broker symbol, server-time candle, volume step, stop distance, and execution behavior match your intended setup.

## License key rotation

The source currently embeds the public key paired with `keys/issuer_private.pem`. If the private key is lost or compromised, generate a replacement pair and update the EA public blob before distributing a newly compiled EA. Keep issuer key material outside customer installations and private repositories.

## Version 1.05: stop-loss re-entry fix

Retest confirmations are accepted only while flat and after the previous exit has been reconciled. Opening a position consumes both armed flags. The EA persists the tracked position identifier and reconciles its exit history before another entry, so a tick arriving before the stop-loss transaction callback cannot reuse an old setup. Exit deals are counted once even when both reconciliation and callbacks see them. After a buy SL, only sells are eligible; after a sell SL, only buys are eligible, in both entry modes. A buy stop must be below Bid and a sell stop above Ask.

Validation: MetaEditor compiled `TimeCandle EA.mq5` with zero errors and zero warnings (see `reentry-compile.log`). Broker execution has not been replayed here.

Strategy Tester regression checklist (use Every tick based on real ticks):

- Retest: buy entry, another candle closes above High while the buy is open, then price falls through Low. Expect one buy and one SL, no second buy from that confirmation.
- Mirror the same sequence for a sell. Expect no duplicate sell.
- After a buy SL, a fresh close below Low followed by a retest can sell; after a sell SL, a fresh close above High followed by a retest can buy.
- Direct: a crossing while the previous position is open must not be queued for entry after its exit; require a fresh crossing. Same-side entries after SL must be blocked.
- Verify the SL limit counts each exit once, and a restart with a tracked position preserves the entry block until its exit is reconciled.
- With spread straddling the stop boundary (Bid <= buy SL, or Ask >= sell SL), reject the new entry.

Replace the installed EA with the newly compiled binary and reload it to use this fix. The workspace build does not update an already running terminal EA automatically.

## Version 1.06: chart status and manual SL reset

The status display uses an opaque panel with contrasting text, automatically adapting when the chart background changes. `InpStatusFontSize` (Status font size) defaults to 12 and accepts 9�20.

Click **Reset SL count** on the chart to clear the daily SL counter, including after the three-SL default limit. Reset is refused while an EA position or its exit reconciliation is pending. It clears stale entry signals and requires a fresh eligible signal. It preserves timing levels, the post-SL direction restriction, realized P/L, target stops, end-time stops, range restrictions and license validation. Thus a reset does not guarantee trading resumes if another stop condition applies. The reset is saved across restarts. With Repeat daily enabled, the usual broker-day reset also clears the counter automatically.

Compiled with zero errors and zero warnings (`panel-compile.log`). Live chart rendering and button interaction still require terminal verification. After installing/reloading the new binary, check black and white chart backgrounds, change the font size, and verify the counter reset after the SL limit on a demo/test chart.

## Version 1.07: compact chart overlay

Restores compact text without an opaque background panel. Text switches between light and dark with the chart background. Default Status font size is now 9; line spacing and the Reset SL count button are smaller. Existing chart/template input values may retain font size 12: set Status font size to 9 when upgrading. Trading and reset behavior are unchanged.

## Version 1.09: timing changes after a session stop

Changing Start time or Candle timeframe clears old levels and signal/quote state. The EA now retries capture of the configured closed candle even when trading is stopped by the target or end time. Previously the stopped-session flag prevented recapture and left High / Low at Waiting. Target, realized P/L and SL limits are preserved; updating the reference candle does not start a new trading session. A future or still-open candle remains Waiting until it closes, and missing broker history is retried. Start time uses broker time and must match the candle opening time exactly.

## Version 1.10: multiple sequential timing sessions

Changing Start time or Candle timeframe now requests a fresh session, superseding the v1.09 behavior of preserving the previous session's limits on timing changes. Once the previous position and exit reconciliation are complete, the EA resets SL count, realized target points, target/finished/range flags, direction restriction, candle levels and entry signals. It captures the newly configured candle after it closes and applies the same strategy, target and maximum-SL rules again. A terminal restart or font change with the same timing configuration preserves the current session and its limits.

If a position is still open, the new session waits for its exit; changing the time does not close the position. The pending request survives restart. The configured end time still applies, so extend it if the next session is later. Times use broker/server time. This supports sequential sessions on one EA instance, not concurrent schedules. Compile validation: zero errors/warnings; live/session replay remains to be verified in Strategy Tester.

## Developer guide (Latest)

The EA remains in `TimeCandle EA.mq5`, with named sections and small functions so installation still requires only that source and `LicenseGate.mqh`. The latest source reorganizes existing statements without changing strategy behavior, input identifiers/labels, persistence keys, or chart layout. The license implementation remains isolated in `LicenseGate.mqh`.

### Where to make changes

| Concern | Functions |
| --- | --- |
| Inputs and runtime state | Configuration and runtime state section at the top |
| Saved state and timing-change detection | `SaveState`, `LoadState`, `StateKey` |
| New sessions and daily/end-time rules | `ResetDay`, `StartRequestedSession`, `ApplySessionClock` |
| Timing candle selection and range filter | `ReadSignalCandle` |
| Shared entry restrictions | `CanEnter`, `OpenPosition` |
| Closed-candle confirmation and retest | `ProcessRetestEntry` |
| Direct quote crossings | `ProcessDirectEntry` |
| Broker orders and volume | `OpenPosition`, `NormalizeVolume`, `CloseOwnPositions` |
| Open and realized target checks | `UpdateOpenTarget`, `CheckRealizedTarget`, `AccumulateRealizedPoints` |
| SL counting and next direction | `RecordStopLoss` |
| Exit history and duplicate-event handling | `ReconcilePosition`, `HandleExitDeal`, `OnTradeTransaction` |
| Chart text, styling and button | `BuildStatusLines`, `ShowChartStatus`, `PanelObject`, `OnChartEvent` |
| Manual SL reset | `ResetStopLossAllowance` |
| License checks and Telegram | `RefreshLicenseStatus`, `UpdateLicenseIfDue`, `LoadTelegramConfig`, `SendTelegramAlert` |

### Processing order

Both `OnTick` and `OnTimer` call `Process`. It refreshes the license, applies the session clock, reconciles broker exits, checks the open target, starts any requested session, captures the timing candle, evaluates entries, then updates the quote baseline and chart. Keep exit reconciliation before new-session resets and new entries. `ProcessDirectEntry` expects its caller to check `CanEnter` first; `OpenPosition` also validates entry eligibility and direction before submission.

`OnTradeTransaction` and history reconciliation can see the same exit. `g_lastExitDeal` deduplicates exit accounting. `g_entryPending` and `g_positionId` block reuse of a signal while the broker position/exit is unresolved. A missing position alone is not permission to enter. Entry consumes both armed flags. `g_lastSignalBar` prevents reusing the same closed confirmation bar.

A timing/timeframe change sets `g_sessionResetPending`. Once flat and reconciled, `StartRequestedSession` resets the session counters and signals while retaining exit deduplication. The manual reset button only clears the SL allowance and stale signals: it does not perform a full session reset. Do not merge these two reset paths.

Prices, candle ranges and targets use absolute price units; deviation uses broker points. Session target progress is realized price movement plus the current open movement. Start/end times use broker time. Persisted keys use account login, magic number and symbol; changing their names requires a migration decision. Use distinct magic numbers for independent EA instances on the same symbol/account.

### Validation when editing

1. For this refactor, run `python tools/verify_refactor.py`. It expands the nine extracted helpers and checks that the remaining source tokens and statement order match the frozen v1.10 baseline, except the release version. It is a refactor equivalence check, not an execution simulator. Intentional future behavior changes need scenario tests rather than silently regenerating this baseline.
2. Compile with MetaEditor/F7. The latest build has zero errors and zero warnings (`refactor-compile.log`). Preserve trailing comments on `input` declarations: MT5 uses them as displayed input labels.
3. Before distributing strategy changes, replay both buy and sell stop-outs, direct/retest entries, target/SL stops, timing changes after a stop, restart recovery, and a timing change while a position is open. Verify chart theme, spacing and reset interaction separately. Compilation and source equivalence do not replace a Strategy Tester replay.

The current EA is distributed as **Latest**, using the existing `TimeCandle EA.mq5` and `TimeCandle EA.ex5` filenames without a numbered version property. Numbered sections above are historical change notes only.
