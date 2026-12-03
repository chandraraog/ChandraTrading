#property strict
#property description "TimeCandle EA - Significant Time Candle A Expert Advisor"

#include <Trade/Trade.mqh>
#include "LicenseGate.mqh"

// -----------------------------------------------------------------------------
// Configuration and runtime state
// -----------------------------------------------------------------------------
enum STC_ENTRY_MODE
{
   Retest = 0,
   Direct = 1
};
input string InpTradeSymbol = "";                                          // Symbol (blank = chart)
input ENUM_TIMEFRAMES InpSignalTimeframe = PERIOD_M1;                      // Candle timeframe
input string InpStartTime = "04:00";                                       // Start time (broker time)
input string InpEndTime = "23:00";                                         // End time (broker time)
input double InpLotSize = 0.01;                                            // Lot size
input STC_ENTRY_MODE InpEntryMode = Retest;                                // Entry mode
input double InpMaxCandleRange = 10.0;                                     // Max candle range (0 = off)
input double InpTargetPoints = 10.0;                                       // Target (price units; 0 = off)
input int InpMaxSLsAllowed = 3;                                            // Max SLs (0 = unlimited)
input bool InpRepeatDaily = true;                                          // Repeat daily
input ulong InpMagicNumber = 540401;                                       // Trade ID
input uint InpDeviationPoints = 20;                                        // Max deviation (points)
input string InpTelegramConfigFile = "TimeCandleEA_Telegram.ini";          // Telegram config file

input int InpStatusFontSize = 9;                                           // Status font size (9-20)

// Broker ownership and exit reconciliation. Never clear these in a session reset.
CTrade trade;
ulong g_positionId = 0, g_lastExitDeal = 0;
bool g_entryPending = false;
bool g_sessionResetPending = false;
string g_symbol;
int g_startMinute = 240, g_endMinute = 1380;
// Session counters and direction restriction; persisted in terminal globals.
int g_dayKey = 0, g_slCount = 0;
int g_nextDir = 0;
// 0 = either side, 1 = buy only (after a sell SL), -1 = sell only (after a buy SL)
// Signal lifecycle: capture -> confirm -> retest/cross -> consume -> reconcile.
datetime g_lastSignalBar = 0;
// last closed bar already used to arm an entry
datetime g_candleTime = 0;
double g_candleHigh = 0, g_candleLow = 0, g_realizedPoints = 0;
bool g_haveCandle = false, g_buyArmed = false, g_sellArmed = false, g_targetHit = false, g_dayFinished = false,
   g_rangeBlocked = false;
double g_prevBid = 0, g_prevAsk = 0;
string g_statePrefix;
// Runtime services and chart status.
bool g_licenseOk = false;
bool g_eaActive = false;
string g_licenseReason = "";
datetime g_lastLicenseCheck = 0;
string g_telegramToken = "", g_telegramChatId = "";

// -----------------------------------------------------------------------------
// Telegram configuration and notifications
// -----------------------------------------------------------------------------
string TrimValue(string value)
{
   StringTrimLeft(value);
   StringTrimRight(value);
   if (StringLen(value) >= 2)
   {
      string first = StringSubstr(value, 0, 1), last = StringSubstr(value, StringLen(value) - 1, 1);
      if ((first == "\"" && last == "\"") || (first == "'" && last == "'"))
         value = StringSubstr(value, 1, StringLen(value) - 2);
   }
   return value;
}

bool LoadTelegramConfig()
{
   g_telegramToken = "";
   g_telegramChatId = "";
   if (InpTelegramConfigFile == "")
      return false;
   int file = FileOpen(InpTelegramConfigFile, FILE_READ | FILE_TXT | FILE_ANSI);
   if (file == INVALID_HANDLE)
      return false;
   while (!FileIsEnding(file))
   {
      string line = TrimValue(FileReadString(file));
      if (line == "" || StringSubstr(line, 0, 1) == "#" || StringSubstr(line, 0, 1) == ";")
         continue;
      int equals = StringFind(line, "=");
      if (equals <= 0)
         continue;
      string key = TrimValue(StringSubstr(line, 0, equals));
      string value = TrimValue(StringSubstr(line, equals + 1));
      if (key == "TELEGRAM_BOT_TOKEN")
         g_telegramToken = value;
      else if (key == "TELEGRAM_CHAT_ID")
         g_telegramChatId = value;
   }
   FileClose(file);
   return g_telegramToken != "" && g_telegramChatId != "";
}

void SendTelegramAlert(const string message)
{
   if (g_telegramToken == "" || g_telegramChatId == "")
      return;
   string url = "https://api.telegram.org/bot" + g_telegramToken + "/sendMessage";
   string safeMessage = message;
   StringReplace(safeMessage, "\\", "\\\\");
   StringReplace(safeMessage, "\"", "\\\"");
   StringReplace(safeMessage, "\r", "");
   StringReplace(safeMessage, "\n", "\\n");
   string body = "{\"chat_id\":\"" + g_telegramChatId + "\",\"text\":\"" + safeMessage + "\"}";
   char data[], result[];
   string headers = "Content-Type: application/json\r\n", responseHeaders;
   int size = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   if (size <= 1)
      return;
   ArrayResize(data, size - 1);
   ResetLastError();
   WebRequest("POST", url, headers, 5000, data, result, responseHeaders);
   // Invalid settings, network errors, and rejected bot credentials are intentionally silent.
}

// -----------------------------------------------------------------------------
// Broker time helpers
// -----------------------------------------------------------------------------
int DateKey(datetime when)
{
   MqlDateTime d;
   TimeToStruct(when, d);
   return d.year * 10000 + d.mon * 100 + d.day;
}

int MinuteOfDay(datetime when)
{
   MqlDateTime d;
   TimeToStruct(when, d);
   return d.hour * 60 + d.min;
}

bool ParseClock(const string value, int &minute)
{
   if (StringLen(value) != 5 || StringSubstr(value, 2, 1) != ":")
      return false;
   int h = (int)StringToInteger(StringSubstr(value, 0, 2));
   int m = (int)StringToInteger(StringSubstr(value, 3, 2));
   if (h < 0 || h > 23 || m < 0 || m > 59)
      return false;
   minute = h * 60 + m;
   return true;
}
// -----------------------------------------------------------------------------
// Persistent session state (keep key names stable)
// -----------------------------------------------------------------------------
string StateKey(const string suffix)
{
   return g_statePrefix + suffix;
}

void SaveState()
{
   GlobalVariableSet(StateKey("position"),(double)g_positionId);
   GlobalVariableSet(StateKey("exitdeal"),(double)g_lastExitDeal);
   GlobalVariableSet(StateKey("pending"), g_entryPending ? 1 : 0);
   GlobalVariableSet(StateKey("newsession"), g_sessionResetPending ? 1 : 0);
   GlobalVariableSet(StateKey("day"), g_dayKey);
   GlobalVariableSet(StateKey("sl"), g_slCount);
   GlobalVariableSet(StateKey("range"), g_haveCandle ? 1 : 0);
   GlobalVariableSet(StateKey("time"),(double)g_candleTime);
   GlobalVariableSet(StateKey("high"), g_candleHigh);
   GlobalVariableSet(StateKey("low"), g_candleLow);
   GlobalVariableSet(StateKey("buy"), g_buyArmed ? 1 : 0);
   GlobalVariableSet(StateKey("sell"), g_sellArmed ? 1 : 0);
   GlobalVariableSet(StateKey("target"), g_targetHit ? 1 : 0);
   GlobalVariableSet(StateKey("finished"), g_dayFinished ? 1 : 0);
   GlobalVariableSet(StateKey("realized"), g_realizedPoints);
   GlobalVariableSet(StateKey("start"), g_startMinute);
   GlobalVariableSet(StateKey("tf"),(int)InpSignalTimeframe);
   GlobalVariableSet(StateKey("rangeblock"), g_rangeBlocked ? 1 : 0);
   GlobalVariableSet(StateKey("armbar"),(double)g_lastSignalBar);
   GlobalVariableSet(StateKey("nextdir"), g_nextDir);
}

bool LoadState()
{
   if (!GlobalVariableCheck(StateKey("day")) || (int)GlobalVariableGet(StateKey("day")) != g_dayKey)
      return false;
   g_positionId = (ulong)GlobalVariableGet(StateKey("position"));
   g_lastExitDeal = (ulong)GlobalVariableGet(StateKey("exitdeal"));
   g_entryPending = GlobalVariableGet(StateKey("pending")) > 0.5;
   g_sessionResetPending = GlobalVariableGet(StateKey("newsession")) > 0.5;
   g_slCount = (int)GlobalVariableGet(StateKey("sl"));
   g_haveCandle = GlobalVariableGet(StateKey("range")) > 0.5;
   g_candleTime = (datetime)GlobalVariableGet(StateKey("time"));
   g_candleHigh = GlobalVariableGet(StateKey("high"));
   g_candleLow = GlobalVariableGet(StateKey("low"));
   g_buyArmed = GlobalVariableGet(StateKey("buy")) > 0.5;
   g_sellArmed = GlobalVariableGet(StateKey("sell")) > 0.5;
   g_targetHit = GlobalVariableGet(StateKey("target")) > 0.5;
   g_dayFinished = GlobalVariableGet(StateKey("finished")) > 0.5;
   g_realizedPoints = GlobalVariableGet(StateKey("realized"));
   g_rangeBlocked = GlobalVariableCheck(StateKey("rangeblock")) && GlobalVariableGet(StateKey("rangeblock")) > 0.5;
   g_nextDir = GlobalVariableCheck(StateKey("nextdir")) ?(int)GlobalVariableGet(StateKey("nextdir")) : 0;
   g_lastSignalBar = GlobalVariableCheck(StateKey("armbar")) ?(datetime)GlobalVariableGet(StateKey("armbar")) : 0;
   bool timingChanged = !GlobalVariableCheck(StateKey("start")) || !GlobalVariableCheck(StateKey("tf")) ||
   (int)GlobalVariableGet(StateKey("start")) != g_startMinute ||
   (int)GlobalVariableGet(StateKey("tf")) != (int)InpSignalTimeframe;
   if (timingChanged)
   {
      // Keep the old session intact until any open position has exited.
      // Persist the request so a restart cannot lose the requested new session.
      g_sessionResetPending = true;
      g_buyArmed = false;
      g_sellArmed = false;
      Print("STC A new session requested: ", InpStartTime, " ", EnumToString(InpSignalTimeframe));
      SaveState();
   }
   return true;
}
// -----------------------------------------------------------------------------
// Owned position access
// -----------------------------------------------------------------------------
bool SelectOwnPosition(ulong & ticket)
{
   for (int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if (t == 0)
         continue;
      if (PositionGetString(POSITION_SYMBOL) == g_symbol &&(ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         ticket = t;
         return true;
      }
   }
   return false;
}

bool CloseOwnPositions()
{
   bool result = true;
   for (int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if (t == 0 || PositionGetString(POSITION_SYMBOL) != g_symbol || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;
      if (!trade.PositionClose(t))
         result = false;
   }
   return result;
}
// -----------------------------------------------------------------------------
// Session lifecycle and timing candle capture
// -----------------------------------------------------------------------------
void ResetDay(int day)
{
   g_dayKey = day;
   g_slCount = 0;
   g_lastSignalBar = 0;
   g_nextDir = 0;
   g_candleTime = 0;
   g_candleHigh = 0;
   g_candleLow = 0;
   g_realizedPoints = 0;
   g_haveCandle = false;
   g_buyArmed = false;
   g_sellArmed = false;
   g_targetHit = false;
   g_dayFinished = false;
   g_rangeBlocked = false;
   SaveState();
}

void StartRequestedSession(const datetime now)
{
   if (!g_sessionResetPending)
      return;
   ulong ticket;
   if (g_entryPending || g_positionId != 0 || SelectOwnPosition(ticket))
      return;
   // Reset session counters and signals, retaining exit-deal deduplication.
   g_sessionResetPending = false;
   g_prevBid = 0;
   g_prevAsk = 0;
   ResetDay(DateKey(now));
   if (IsEndReached(now))
   {
      g_dayFinished = true;
      SaveState();
   }
   GlobalVariablesFlush();
      Print("STC A fresh session started: ", InpStartTime, " ", EnumToString(InpSignalTimeframe),
   " | SL count and realized target points reset.");
}

bool ReadSignalCandle(datetime dayStart)
{
   MqlDateTime d;
   TimeToStruct(dayStart, d);
   d.hour = g_startMinute / 60;
   d.min = g_startMinute % 60;
   d.sec = 0;
   datetime wanted = StructToTime(d);
   MqlRates bar[];
   ArraySetAsSeries(bar, false);
   int copied = CopyRates(g_symbol, InpSignalTimeframe, wanted, 1, bar);
   if (copied != 1 || bar[0].time != wanted)
      return false;
   int period = PeriodSeconds(InpSignalTimeframe);
   if (period <= 0 || TimeTradeServer() < wanted + period)
      return false;
   g_candleTime = bar[0].time;
   g_candleHigh = bar[0].high;
   g_candleLow = bar[0].low;
   g_haveCandle = true;
   Print("STC A captured timing candle ", TimeToString(g_candleTime, TIME_DATE | TIME_MINUTES), " High=",
      DoubleToString(g_candleHigh,(int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS)), " Low=",
      DoubleToString(g_candleLow,(int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS)));
   if (InpMaxCandleRange > 0 && g_candleHigh - g_candleLow >= InpMaxCandleRange)
   {
      g_dayFinished = true;
      g_rangeBlocked = true;
      Print("STC A: timing candle range reached the configured limit.");
   }
   SaveState();
   return true;
}

bool IsEndReached(datetime now)
{
   return MinuteOfDay(now) >= g_endMinute;
}
// -----------------------------------------------------------------------------
// Entry eligibility and display status
// -----------------------------------------------------------------------------
bool CanEnter()
{
   if (g_sessionResetPending || g_entryPending || g_positionId != 0 || !g_licenseOk || g_dayFinished ||
      g_targetHit || !g_haveCandle)
      return false;
   if (InpMaxSLsAllowed > 0 && g_slCount >= InpMaxSLsAllowed)
      return false;
   ulong ticket;
   if (SelectOwnPosition(ticket))
      return false;
   return true;
}

string TradingStatus()
{
   if (!TerminalInfoInteger(TERMINAL_CONNECTED))
      return "Waiting for MT5 connection";
   if (!g_licenseOk)
      return "License invalid or expired";
   if (!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
      return "Enable Algo Trading";
   if (g_sessionResetPending)
      return "New session waiting for previous exit";
   if (InpMaxSLsAllowed > 0 && g_slCount >= InpMaxSLsAllowed)
      return "Stopped: Max SL Hit";
   if (g_targetHit)
      return "Stopped: Target reached";
   if (g_dayFinished)
      return "Stopped for day";
   if (!g_haveCandle)
      return "Waiting for timing candle";
   return "Monitoring for entry";
}
// -----------------------------------------------------------------------------
// Chart display and manual SL reset
// -----------------------------------------------------------------------------
string PanelName(const string suffix)
{
   return "TimeCandle.Status." + suffix;
}

void PanelObject(const string name, const ENUM_OBJECT type, const int x, const int y)
{
   if (ObjectFind(0, name) < 0)
      ObjectCreate(0, name, type, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetInteger(0, name, OBJPROP_BACK, false);
}
// Display content only; object placement and styling belong to ShowChartStatus().
void BuildStatusLines(string &lines[])
{
   lines[0] = "MT5 Connection: " +(TerminalInfoInteger(TERMINAL_CONNECTED) ? "CONNECTED" : "DISCONNECTED");
   lines[1] = "TimeCandle EA: " +(g_eaActive ? "ACTIVE" : "STARTING");
   lines[2] = "Trading: " + TradingStatus();
   lines[3] = "Symbol / " + EnumToString(InpSignalTimeframe) + ": " + g_symbol;
   lines[4] = "Start: " + InpStartTime + " | Candle: " +(g_haveCandle ? TimeToString(g_candleTime,
      TIME_MINUTES) : "not captured yet");
   lines[5] = "High / Low: " +(g_haveCandle ? DoubleToString(g_candleHigh,(int)SymbolInfoInteger(g_symbol,
      SYMBOL_DIGITS)) + " / " + DoubleToString(g_candleLow,(int)SymbolInfoInteger(g_symbol,
      SYMBOL_DIGITS)) : "Waiting");
   lines[6] = "SL Hit: " + (string)g_slCount + " / " +(InpMaxSLsAllowed > 0 ?(string)InpMaxSLsAllowed : "No limit");
   lines[7] = "License: " + g_licenseReason;
}

void ShowChartStatus()
{
   // Compact text overlay, with contrast selected from the chart background.
   color chartBg = (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND);
   uint rgb =(uint) chartBg;
   bool dark =(299 *(rgb & 255) + 587 *((rgb >> 8) & 255) + 114 *((rgb >> 16) & 255)) < 128000;
   color foreground = dark ? clrWhite : C'20,24,30';
   int font = InpStatusFontSize, lineHeight = (int)MathCeil(font * 1.5) + 1;
   const int statusTop = 30;
   // Leave room for the native symbol/OHLC header.
   string lines[8];
   BuildStatusLines(lines);
   ObjectDelete(0, PanelName("Background"));
   for (int i = 0; i < 8; i++)
   {
      string name = PanelName("Line" + (string)i);
      PanelObject(name, OBJ_LABEL, 5, statusTop + i * lineHeight);
      ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, font);
      ObjectSetInteger(0, name, OBJPROP_COLOR, foreground);
      ObjectSetString(0, name, OBJPROP_FONT, "Arial");
      ObjectSetString(0, name, OBJPROP_TEXT, lines[i]);
   }
   string button = PanelName("ResetSL");
   PanelObject(button, OBJ_BUTTON, 5, statusTop + 3 + 8 * lineHeight);
   ObjectSetInteger(0, button, OBJPROP_XSIZE, 12 * font + 12);
   ObjectSetInteger(0, button, OBJPROP_YSIZE, lineHeight + 3);
   ObjectSetInteger(0, button, OBJPROP_FONTSIZE, font);
   ObjectSetInteger(0, button, OBJPROP_COLOR, clrWhite);
   ObjectSetInteger(0, button, OBJPROP_BGCOLOR, C'38,94,156');
   ObjectSetInteger(0, button, OBJPROP_ZORDER, 10);
   ObjectSetString(0, button, OBJPROP_TEXT, "Reset SL count");
   Comment("");
   ChartRedraw();
}
// Manual reset affects SL allowance only, not target progress or direction.
void ResetStopLossAllowance()
{
   ReconcilePosition();
   ulong ticket;
   if (g_entryPending || g_positionId != 0 || SelectOwnPosition(ticket))
   {
      Print("TimeCandle EA: SL reset unavailable while a position or exit is pending.");
      ShowChartStatus();
      return;
   }
   // Reset only the SL allowance, retaining session P/L, levels, direction,
   // target/end-time/range stops, and license checks. Require a fresh setup.
   g_slCount = 0;
   g_buyArmed = false;
   g_sellArmed = false;
   g_lastSignalBar = iTime(g_symbol, InpSignalTimeframe, 1);
   g_prevBid = 0;
   g_prevAsk = 0;
   SaveState();
   GlobalVariablesFlush();
   Print("TimeCandle EA: SL count manually reset. Waiting for a fresh eligible signal; other session limits remain active.");
   ShowChartStatus();
}

void OnChartEvent(const int id, const long & lparam, const double & dparam, const string &sparam)
{
   if (id == CHARTEVENT_CHART_CHANGE)
   {
      ShowChartStatus();
      return;
   }
   if (id != CHARTEVENT_OBJECT_CLICK || sparam != PanelName("ResetSL"))
      return;
   ObjectSetInteger(0, PanelName("ResetSL"), OBJPROP_STATE, false);
   ResetStopLossAllowance();
}
// -----------------------------------------------------------------------------
// License validation
// -----------------------------------------------------------------------------
void RefreshLicenseStatus()
{
   // MQL5 Cloud agents prohibit DLL calls. Tests have no live account exposure,
   // so allow Strategy Tester runs without the offline DLL-based license check.
   if (MQLInfoInteger(MQL_TESTER))
   {
      g_licenseOk = true;
      g_licenseReason = "Strategy Tester - license check skipped";
      return;
   }
   g_licenseOk = ValidateStcLicense(g_licenseReason);
   if (!g_licenseOk)
      Print("STC A license check failed: ", g_licenseReason);
}
// -----------------------------------------------------------------------------
// Order execution and open-position target
// -----------------------------------------------------------------------------
double NormalizeVolume(double lots)
{
   double minv = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN), maxv = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_STEP);
   if (step <= 0)
      return 0;
   lots = MathMax(minv, MathMin(maxv, lots));
   lots = MathFloor(lots / step + 1e-8) * step;
   int digits = 2;
   if (step < 0.01)
      digits = 3;
   if (step < 0.001)
      digits = 4;
   return NormalizeDouble(lots, digits);
}

bool OpenPosition(const bool buy)
{
   if (!CanEnter())
      return false;
   if ((buy && g_nextDir < 0) || (!buy && g_nextDir > 0))
      return false;
   MqlTick tick;
   if (!SymbolInfoTick(g_symbol, tick))
      return false;
   double sl = buy ? g_candleLow : g_candleHigh;
   if ((buy && sl >= tick.bid) || (!buy && sl <= tick.ask))
   {
      Print("STC A: computed stop-loss is on the wrong side of market.");
      return false;
   }
   double vol = NormalizeVolume(InpLotSize);
   if (vol <= 0)
      return false;
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpDeviationPoints);
   bool ok = buy ? trade.Buy(vol, g_symbol, 0, NormalizeDouble(sl,(int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS)),
      0, "STC A") : trade.Sell(vol, g_symbol, 0, NormalizeDouble(sl,(int)SymbolInfoInteger(g_symbol,
      SYMBOL_DIGITS)), 0, "STC A");
   uint retcode = trade.ResultRetcode();
   ok = ok &&(retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_DONE_PARTIAL ||
      retcode == TRADE_RETCODE_PLACED);
   if (!ok)
      Print("STC A order failed: ", trade.ResultRetcodeDescription());
   else
   {
      // Latch before another tick/timer can reuse this setup. The position
      // may already be stopped out before its transaction callback arrives.
      g_entryPending = true;
      g_buyArmed = false;
      g_sellArmed = false;
      if (trade.ResultDeal() != 0 && HistoryDealSelect(trade.ResultDeal()))
         g_positionId = (ulong)HistoryDealGetInteger(trade.ResultDeal(), DEAL_POSITION_ID);
      SaveState();
   }
   return ok;
}

void UpdateOpenTarget()
{
   if (InpTargetPoints <= 0 || g_targetHit)
      return;
   ulong ticket;
   if (!SelectOwnPosition(ticket))
      return;
   double entry = PositionGetDouble(POSITION_PRICE_OPEN),
      mark = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? SymbolInfoDouble(g_symbol,
      SYMBOL_BID) : SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   double move = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? mark - entry : entry - mark;
   if (g_realizedPoints + move >= InpTargetPoints)
   {
      if (CloseOwnPositions())
      {
         bool notify = !g_targetHit;
         g_targetHit = true;
         g_dayFinished = true;
         SaveState();
         Print("STC A session target reached.");
         if (notify)
            SendTelegramAlert("TimeCandle EA: session target reached | " + g_symbol + " | " + EnumToString(InpSignalTimeframe));
      }
   }
}
// Refresh the license on each tester update, or once per minute live.
// -----------------------------------------------------------------------------
// Processing stages and entry strategies
// -----------------------------------------------------------------------------
void UpdateLicenseIfDue(const datetime now)
{
   if (MQLInfoInteger(MQL_TESTER))
   {
      g_lastLicenseCheck = now;
      RefreshLicenseStatus();
   }
   else if (g_lastLicenseCheck == 0 || now - g_lastLicenseCheck >= 60)
   {
      g_lastLicenseCheck = now;
      RefreshLicenseStatus();
   }
}

// Apply broker-day rollover and the configured end-time stop.
void ApplySessionClock(const datetime now)
{
   int today = DateKey(now);
   if (today != g_dayKey)
   {
      if (InpRepeatDaily)
         ResetDay(today);
      else
      {
         g_dayFinished = true;
         SaveState();
      }
   }
   if (IsEndReached(now))
   {
      CloseOwnPositions();
      g_dayFinished = true;
      SaveState();
   }
}

// Consume each closed confirmation bar once; entry still requires CanEnter().
void ProcessRetestEntry(const MqlTick &tick)
{
   MqlRates closed[];
   ArraySetAsSeries(closed, true);
   if (CopyRates(g_symbol, InpSignalTimeframe, 1, 1, closed) == 1 && closed[0].time > g_candleTime &&
      closed[0].time > g_lastSignalBar)
   {
      g_lastSignalBar = closed[0].time;
      // each closed bar can arm only once, so a stopped-out trade is not re-entered on the same breakout bar
      if (CanEnter() && closed[0].close > g_candleHigh && g_nextDir >= 0)
      {
         g_buyArmed = true;
         g_sellArmed = false;
      }
      else if (CanEnter() && closed[0].close < g_candleLow && g_nextDir <= 0)
      {
         g_sellArmed = true;
         g_buyArmed = false;
      }
      SaveState();
   }
   if (CanEnter() && g_buyArmed && tick.ask <= g_candleHigh && tick.ask >= g_candleLow)
   {
      if (OpenPosition(true))
      {
         g_buyArmed = false;
         SaveState();
      }
   }
   else if (CanEnter() && g_sellArmed && tick.bid >= g_candleLow && tick.bid <= g_candleHigh)
   {
      if (OpenPosition(false))
      {
         g_sellArmed = false;
         SaveState();
      }
   }
}

// Detect a new quote crossing. The caller checks CanEnter() first.
void ProcessDirectEntry(const MqlTick &tick)
{
   if (g_prevAsk > 0 && g_prevAsk <= g_candleHigh && tick.ask > g_candleHigh)
      OpenPosition(true);
   else if (g_prevBid > 0 && g_prevBid >= g_candleLow && tick.bid < g_candleLow)
      OpenPosition(false);
}

// -----------------------------------------------------------------------------
// Tick/timer orchestration (ordering is intentional)
// -----------------------------------------------------------------------------
void Process()
{
   datetime now = TimeTradeServer();
   if (now <= 0)
      now = TimeCurrent();
   UpdateLicenseIfDue(now);
   ApplySessionClock(now);
   ReconcilePosition();
   UpdateOpenTarget();
   StartRequestedSession(now);
   // Refresh configured levels even when target/end-time limits stop trading.
   // Capturing a candle does not grant permission to enter a position.
   if (!g_haveCandle && !g_sessionResetPending)
      ReadSignalCandle(now);
   if (!g_licenseOk || g_dayFinished || !g_haveCandle || !TerminalInfoInteger(TERMINAL_CONNECTED) ||
      !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      ShowChartStatus();
      return;
   }
   MqlTick tick;
   if (!SymbolInfoTick(g_symbol, tick))
   {
      ShowChartStatus();
      return;
   }
   if (InpEntryMode == Retest)
   {
      ProcessRetestEntry(tick);
   }
   else if (CanEnter())
   {
      ProcessDirectEntry(tick);
   }
   g_prevBid = tick.bid;
   g_prevAsk = tick.ask;
   ShowChartStatus();
}
// -----------------------------------------------------------------------------
// MT5 lifecycle callbacks
// -----------------------------------------------------------------------------
int OnInit()
{
   LoadTelegramConfig();
   g_symbol = InpTradeSymbol == "" ? _Symbol : InpTradeSymbol;
   if (InpTradeSymbol != "" && !SymbolSelect(g_symbol, true))
   {
      Print("STC A could not select the configured symbol: ", g_symbol);
      return INIT_FAILED;
   }
   if (!ParseClock(InpStartTime, g_startMinute) || !ParseClock(InpEndTime, g_endMinute) || g_startMinute >= g_endMinute)
   {
      Print("Start/End must be valid HH:MM values and Start must precede End.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if (InpStatusFontSize < 9 || InpStatusFontSize > 20 || InpLotSize <= 0 || InpMaxCandleRange < 0 ||
      InpTargetPoints < 0 || InpMaxSLsAllowed < 0)
      return INIT_PARAMETERS_INCORRECT;
   string login = (string)AccountInfoInteger(ACCOUNT_LOGIN);
   g_statePrefix = "STCA." + login + "." + (string)InpMagicNumber + "." + g_symbol + ".";
   RefreshLicenseStatus();
   datetime now = TimeTradeServer();
   if (now <= 0)
      now = TimeCurrent();
   g_dayKey = DateKey(now);
   g_lastLicenseCheck = now;
   if (!LoadState())
      ResetDay(g_dayKey);
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpDeviationPoints);
   g_eaActive = true;
   EventSetTimer(1);
   Process();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   g_eaActive = false;
   EventKillTimer();
   ObjectsDeleteAll(0, "TimeCandle.Status.");
   Comment("");
   SaveState();
}

void OnTick()
{
   Process();
}

void OnTimer()
{
   Process();
}
// A closing BUY deal means a SELL position stopped out, and vice versa.
// -----------------------------------------------------------------------------
// Exit accounting and transaction reconciliation
// -----------------------------------------------------------------------------
void RecordStopLoss(const ulong deal)
{
   g_slCount++;
   // Closing deal of a SELL is a BUY deal and vice versa. After a stop-out only the opposite side may trade next.
   long closeType = HistoryDealGetInteger(deal, DEAL_TYPE);
   if (closeType == DEAL_TYPE_BUY)
   {
      g_nextDir = 1;
      g_sellArmed = false;
   }
   else if (closeType == DEAL_TYPE_SELL)
   {
      g_nextDir = - 1;
      g_buyArmed = false;
   }
   SaveState();
   if (InpMaxSLsAllowed > 0 && g_slCount >= InpMaxSLsAllowed)
   {
      Print("STC A stopped: Max SL Hit (", g_slCount, ").");
      SendTelegramAlert("TimeCandle EA: Max SL limit reached | " + g_symbol + " | " + EnumToString(InpSignalTimeframe) + " | SL Hit: " + (string)g_slCount + " / " + (string)InpMaxSLsAllowed + " | New entries stopped");
   }
}

// Convert deal profit to price units, matching the existing session target.
void AccumulateRealizedPoints(const ulong deal)
{
   double profit = HistoryDealGetDouble(deal, DEAL_PROFIT);
   if (profit != 0)
   {
      double tickSize = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_SIZE), tickValue = SymbolInfoDouble(g_symbol,
         SYMBOL_TRADE_TICK_VALUE);
      if (tickSize > 0 && tickValue > 0 && HistoryDealGetDouble(deal, DEAL_VOLUME) > 0)
         g_realizedPoints += profit / HistoryDealGetDouble(deal, DEAL_VOLUME) * tickSize / tickValue;
   }
}

// Stop the session once realized exits alone meet its target.
void CheckRealizedTarget()
{
   if (InpTargetPoints > 0 && g_realizedPoints >= InpTargetPoints && !g_targetHit)
   {
      CloseOwnPositions();
      g_targetHit = true;
      g_dayFinished = true;
      Print("STC A session target reached from realized exits.");
      SendTelegramAlert("TimeCandle EA: session target reached | " + g_symbol + " | " + EnumToString(InpSignalTimeframe));
   }
}

void HandleExitDeal(const ulong deal)
{
   if (deal == 0 || deal <= g_lastExitDeal || !HistoryDealSelect(deal))
      return;
   if (HistoryDealGetString(deal, DEAL_SYMBOL) != g_symbol || (ulong)HistoryDealGetInteger(deal,
      DEAL_MAGIC) != InpMagicNumber)
      return;
   long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
   if (entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      g_lastExitDeal = deal;
      g_buyArmed = false;
      g_sellArmed = false;
      g_lastSignalBar = iTime(g_symbol, InpSignalTimeframe, 1);
      g_prevBid = 0;
      g_prevAsk = 0;
      long why = HistoryDealGetInteger(deal, DEAL_REASON);
      if (why == DEAL_REASON_SL)
      {
         RecordStopLoss(deal);
      }
      AccumulateRealizedPoints(deal);
      CheckRealizedTarget();
      SaveState();
   }
}
// Reconcile history before allowing entries; callback ordering must not decide
// whether a vanished position is treated as a new trading opportunity.
void ReconcilePosition()
{
   ulong ticket;
   if (SelectOwnPosition(ticket))
   {
      g_positionId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      g_entryPending = true;
      g_buyArmed = false;
      g_sellArmed = false;
      SaveState();
      return;
   }
   if (g_positionId == 0)
      return;
   if (!HistorySelectByPosition(g_positionId))
      return;
   ulong exits[];
   int count = 0;
   for (int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong deal = HistoryDealGetTicket(i);
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if (entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
         continue;
      ArrayResize(exits, count + 1);
      exits[count++] = deal;
   }
   if (count == 0)
      return;
   // History is not ready: keep the entry latch closed.
   for (int i = 0; i < count; i++)
      HandleExitDeal(exits[i]);
   g_positionId = 0;
   g_entryPending = false;
   SaveState();
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if (trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0 || !HistoryDealSelect(trans.deal))
      return;
   if (HistoryDealGetString(trans.deal, DEAL_SYMBOL) != g_symbol || (ulong)HistoryDealGetInteger(trans.deal,
      DEAL_MAGIC) != InpMagicNumber)
      return;
   if (trans.deal > g_lastExitDeal && HistoryDealGetInteger(trans.deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
   {
      g_positionId = (ulong)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
      g_entryPending = true;
      g_buyArmed = false;
      g_sellArmed = false;
      SaveState();
   }
   HandleExitDeal(trans.deal);
}
