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
