# STC A Expert Advisor for MT5

Standalone MetaTrader 5 EA for Significant Time Candle A. It includes only the STC A strategy and its offline signed-license check.

## Defaults and inputs

The EA defaults to the chart symbol, M1, 0.01 lot, Retest entry, 04:00 start, 23:00 end, and daily repeat. All inputs can be changed in the EA Inputs tab. Start and end use broker/server time; the signal candle must open exactly at the configured start time and is read after it closes.

- `InpTradeSymbol`: blank uses the chart symbol.
- `InpSignalTimeframe`: timeframe used for the timing and confirmation candles.
- `InpStartTime`, `InpEndTime`: `HH:MM`, broker/server time.
- `InpLotSize`: desired lot size, adjusted to the broker's allowed volume step.
- `InpEntryMode`: Retest or Direct.
- `InpMaxCandleRange`: maximum timing-candle high-low range in raw price units; `0` disables this filter.
- `InpTargetPoints`: session target in raw price units; `0` disables it.
- `InpMaxSLsAllowed`: stop-loss exit limit per broker calendar day; `0` means no limit.
- `InpRepeatDaily`: reset levels and counters for each new broker day.
- `InpMagicNumber`: identifies this EA's trades and stored state.
- `InpDeviationPoints`: allowed execution deviation in broker points.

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
2. Open `MQL5\Experts`. Create a folder such as `STC_A_EA`.
3. Copy `STC_A_EA.mq5` and `LicenseGate.mqh` into that folder, keeping them together.
4. Open `STC_A_EA.mq5` in MetaEditor and press **F7** to compile. The compiled `.ex5` appears beside the source.
5. Copy the generated `.ex5` into the same Experts folder if MetaEditor compiled elsewhere, then in MT5 right-click **Navigator → Expert Advisors → Refresh**.
6. Put the license at `MQL5\Files\STC_A.lic`, open the desired symbol chart, attach **STC_A_EA**, set Inputs, and enable **Algo Trading**.
7. In the EA's Common tab, enable **Allow DLL imports**. The EA uses Windows CryptoAPI to verify its offline RSA signature. If DLL imports are disabled, the EA will not initialize.

Use a demo account first. Confirm that the broker symbol, server-time candle, volume step, stop distance, and execution behavior match your intended setup.

## License key rotation

The source currently embeds the public key paired with `keys/issuer_private.pem`. If the private key is lost or compromised, generate a replacement pair and update the EA public blob before distributing a newly compiled EA. Keep issuer key material outside customer installations and private repositories.
