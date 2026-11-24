#property strict
#property version   "1.03"
#property description "TimeCandle EA - Significant Time Candle A Expert Advisor"

#include <Trade/Trade.mqh>
#include "LicenseGate.mqh"

enum STC_ENTRY_MODE { STC_RETEST=0, STC_DIRECT=1 };
input string          InpTradeSymbol="";              // Symbol (blank uses chart)
input ENUM_TIMEFRAMES InpSignalTimeframe=PERIOD_M1;    // Signal timeframe
input string          InpStartTime="04:00";            // Start time (broker/server)
input string          InpEndTime="23:00";              // End time (broker/server)
input double          InpLotSize=0.01;                  // Lot size
input STC_ENTRY_MODE  InpEntryMode=STC_RETEST;           // Entry mode
input double          InpMaxCandleRange=10.0;           // Maximum candle range (price units, 0 disables)
input double          InpTargetPoints=10.0;              // Session target (price movement, 0 disables)
input int             InpMaxSLsAllowed=3;                // Max stop-loss exits (0 unlimited)
input bool            InpRepeatDaily=true;               // Repeat every broker day
input ulong           InpMagicNumber=540401;             // EA trade identifier
input uint            InpDeviationPoints=20;             // Maximum execution deviation
input string          InpTelegramConfigFile="TimeCandleEA_Telegram.ini"; // Optional Telegram config in MQL5/Files

CTrade trade;
string g_symbol;
int g_startMinute=240,g_endMinute=1380;
int g_dayKey=0,g_slCount=0;
datetime g_candleTime=0;
double g_candleHigh=0,g_candleLow=0,g_realizedPoints=0;
bool g_haveCandle=false,g_buyArmed=false,g_sellArmed=false,g_targetHit=false,g_dayFinished=false,g_rangeBlocked=false;
double g_prevBid=0,g_prevAsk=0;
string g_statePrefix;
bool g_licenseOk=false;
bool g_eaActive=false;
string g_licenseReason="";
datetime g_lastLicenseCheck=0;
string g_telegramToken="",g_telegramChatId="";

string TrimValue(string value)
{
   StringTrimLeft(value); StringTrimRight(value);
   if(StringLen(value)>=2)
   {
      string first=StringSubstr(value,0,1),last=StringSubstr(value,StringLen(value)-1,1);
      if((first=="\"" && last=="\"") || (first=="'" && last=="'"))
         value=StringSubstr(value,1,StringLen(value)-2);
   }
   return value;
}
bool LoadTelegramConfig()
{
   g_telegramToken=""; g_telegramChatId="";
   if(InpTelegramConfigFile=="") return false;
   int file=FileOpen(InpTelegramConfigFile,FILE_READ|FILE_TXT|FILE_ANSI);
   if(file==INVALID_HANDLE) return false;
   while(!FileIsEnding(file))
   {
      string line=TrimValue(FileReadString(file));
      if(line=="" || StringSubstr(line,0,1)=="#" || StringSubstr(line,0,1)==";") continue;
      int equals=StringFind(line,"="); if(equals<=0) continue;
      string key=TrimValue(StringSubstr(line,0,equals));
      string value=TrimValue(StringSubstr(line,equals+1));
      if(key=="TELEGRAM_BOT_TOKEN") g_telegramToken=value;
      else if(key=="TELEGRAM_CHAT_ID") g_telegramChatId=value;
   }
   FileClose(file);
   return g_telegramToken!="" && g_telegramChatId!="";
}
void SendTelegramAlert(const string message)
{
   if(g_telegramToken=="" || g_telegramChatId=="") return;
   string url="https://api.telegram.org/bot"+g_telegramToken+"/sendMessage";
   string safeMessage=message;
   StringReplace(safeMessage,"\\","\\\\"); StringReplace(safeMessage,"\"","\\\"");
   StringReplace(safeMessage,"\r",""); StringReplace(safeMessage,"\n","\\n");
   string body="{\"chat_id\":\""+g_telegramChatId+"\",\"text\":\""+safeMessage+"\"}";
   char data[],result[]; string headers="Content-Type: application/json\r\n",responseHeaders;
   int size=StringToCharArray(body,data,0,WHOLE_ARRAY,CP_UTF8);
   if(size<=1) return;
   ArrayResize(data,size-1);
   ResetLastError();
   WebRequest("POST",url,headers,5000,data,result,responseHeaders);
   // Invalid settings, network errors, and rejected bot credentials are intentionally silent.
}

int DateKey(datetime when)
{
   MqlDateTime d; TimeToStruct(when,d);
   return d.year*10000+d.mon*100+d.day;
}
int MinuteOfDay(datetime when)
{
   MqlDateTime d; TimeToStruct(when,d);
   return d.hour*60+d.min;
}
bool ParseClock(const string value,int &minute)
{
   if(StringLen(value)!=5 || StringSubstr(value,2,1)!=":") return false;
   int h=(int)StringToInteger(StringSubstr(value,0,2));
   int m=(int)StringToInteger(StringSubstr(value,3,2));
   if(h<0 || h>23 || m<0 || m>59) return false;
   minute=h*60+m; return true;
}
string StateKey(const string suffix) { return g_statePrefix+suffix; }
void SaveState()
{
   GlobalVariableSet(StateKey("day"),g_dayKey);
   GlobalVariableSet(StateKey("sl"),g_slCount);
   GlobalVariableSet(StateKey("range"),g_haveCandle?1:0);
   GlobalVariableSet(StateKey("time"),(double)g_candleTime);
   GlobalVariableSet(StateKey("high"),g_candleHigh);
   GlobalVariableSet(StateKey("low"),g_candleLow);
   GlobalVariableSet(StateKey("buy"),g_buyArmed?1:0);
   GlobalVariableSet(StateKey("sell"),g_sellArmed?1:0);
   GlobalVariableSet(StateKey("target"),g_targetHit?1:0);
   GlobalVariableSet(StateKey("finished"),g_dayFinished?1:0);
   GlobalVariableSet(StateKey("realized"),g_realizedPoints);
   GlobalVariableSet(StateKey("start"),g_startMinute);
   GlobalVariableSet(StateKey("tf"),(int)InpSignalTimeframe);
   GlobalVariableSet(StateKey("rangeblock"),g_rangeBlocked?1:0);
}
bool LoadState()
{
   if(!GlobalVariableCheck(StateKey("day")) || (int)GlobalVariableGet(StateKey("day"))!=g_dayKey) return false;
   g_slCount=(int)GlobalVariableGet(StateKey("sl"));
   g_haveCandle=GlobalVariableGet(StateKey("range"))>0.5;
   g_candleTime=(datetime)GlobalVariableGet(StateKey("time"));
   g_candleHigh=GlobalVariableGet(StateKey("high")); g_candleLow=GlobalVariableGet(StateKey("low"));
   g_buyArmed=GlobalVariableGet(StateKey("buy"))>0.5; g_sellArmed=GlobalVariableGet(StateKey("sell"))>0.5;
   g_targetHit=GlobalVariableGet(StateKey("target"))>0.5; g_dayFinished=GlobalVariableGet(StateKey("finished"))>0.5;
   g_realizedPoints=GlobalVariableGet(StateKey("realized"));
   g_rangeBlocked=GlobalVariableCheck(StateKey("rangeblock")) && GlobalVariableGet(StateKey("rangeblock"))>0.5;
   bool timingChanged=!GlobalVariableCheck(StateKey("start")) || !GlobalVariableCheck(StateKey("tf")) ||
      (int)GlobalVariableGet(StateKey("start"))!=g_startMinute ||
      (int)GlobalVariableGet(StateKey("tf"))!=(int)InpSignalTimeframe;
   if(timingChanged)
   {
      g_haveCandle=false; g_candleTime=0; g_candleHigh=0; g_candleLow=0;
      g_buyArmed=false; g_sellArmed=false;
      if(g_rangeBlocked) g_dayFinished=false;
      g_rangeBlocked=false;
      Print("STC A timing changed to ",InpStartTime," ",EnumToString(InpSignalTimeframe),". Recalculating the timing candle from history.");
      SaveState();
   }
   return true;
}
bool SelectOwnPosition(ulong &ticket)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t==0) continue;
      if(PositionGetString(POSITION_SYMBOL)==g_symbol && (ulong)PositionGetInteger(POSITION_MAGIC)==InpMagicNumber)
         { ticket=t; return true; }
   }
   return false;
}
bool CloseOwnPositions()
{
   bool result=true;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t==0 || PositionGetString(POSITION_SYMBOL)!=g_symbol || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagicNumber) continue;
      if(!trade.PositionClose(t)) result=false;
   }
   return result;
}
void ResetDay(int day)
{
   g_dayKey=day; g_slCount=0; g_candleTime=0; g_candleHigh=0; g_candleLow=0; g_realizedPoints=0;
   g_haveCandle=false; g_buyArmed=false; g_sellArmed=false; g_targetHit=false; g_dayFinished=false; g_rangeBlocked=false;
   SaveState();
}
bool ReadSignalCandle(datetime dayStart)
{
   MqlDateTime d; TimeToStruct(dayStart,d); d.hour=g_startMinute/60; d.min=g_startMinute%60; d.sec=0;
   datetime wanted=StructToTime(d);
   MqlRates bar[];
   ArraySetAsSeries(bar,false);
   int copied=CopyRates(g_symbol,InpSignalTimeframe,wanted,1,bar);
   if(copied!=1 || bar[0].time!=wanted) return false;
   int period=PeriodSeconds(InpSignalTimeframe);
   if(period<=0 || TimeTradeServer()<wanted+period) return false;
   g_candleTime=bar[0].time; g_candleHigh=bar[0].high; g_candleLow=bar[0].low; g_haveCandle=true;
   Print("STC A captured timing candle ",TimeToString(g_candleTime,TIME_DATE|TIME_MINUTES)," High=",DoubleToString(g_candleHigh,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS))," Low=",DoubleToString(g_candleLow,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS)));
   if(InpMaxCandleRange>0 && g_candleHigh-g_candleLow>=InpMaxCandleRange)
      { g_dayFinished=true; g_rangeBlocked=true; Print("STC A: timing candle range reached the configured limit."); }
   SaveState(); return true;
}
bool IsEndReached(datetime now) { return MinuteOfDay(now)>=g_endMinute; }
bool CanEnter()
{
   if(!g_licenseOk || g_dayFinished || g_targetHit || !g_haveCandle) return false;
   if(InpMaxSLsAllowed>0 && g_slCount>=InpMaxSLsAllowed) return false;
   ulong ticket; if(SelectOwnPosition(ticket)) return false;
   return true;
}
string TradingStatus()
{
   if(!TerminalInfoInteger(TERMINAL_CONNECTED)) return "Waiting for MT5 connection";
   if(!g_licenseOk) return "License invalid or expired";
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) return "Enable Algo Trading";
   if(InpMaxSLsAllowed>0 && g_slCount>=InpMaxSLsAllowed) return "Stopped: Max SL Hit";
   if(g_targetHit) return "Stopped: Target reached";
   if(g_dayFinished) return "Stopped for day";
   if(!g_haveCandle) return "Waiting for timing candle";
   return "Monitoring for entry";
}
void ShowChartStatus()
{
   string connection=TerminalInfoInteger(TERMINAL_CONNECTED)?"CONNECTED":"DISCONNECTED";
   string ea=(g_eaActive?"ACTIVE":"STARTING");
   string limits=(InpMaxSLsAllowed>0?(string)InpMaxSLsAllowed:"No limit");
   string levels=g_haveCandle?DoubleToString(g_candleHigh,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS))+" / "+DoubleToString(g_candleLow,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS)):"Waiting";
   string candleTime=g_haveCandle?TimeToString(g_candleTime,TIME_MINUTES):"not captured yet";
   Comment("MT5 Connection: ",connection,"\n",
           "TimeCandle EA: ",ea,"\n",
           "Trading: ",TradingStatus(),"\n",
           "Symbol / ",EnumToString(InpSignalTimeframe),": ",g_symbol,"\n",
           "Start time: ",InpStartTime," | Candle captured: ",candleTime,"\n",
           "High / Low: ",levels,"\n",
           "SL Hit: ",g_slCount," / ",limits,"\n",
           "License: ",g_licenseReason);
}
void RefreshLicenseStatus()
{
   // MQL5 Cloud agents prohibit DLL calls. Tests have no live account exposure,
   // so allow Strategy Tester runs without the offline DLL-based license check.
   if(MQLInfoInteger(MQL_TESTER))
   {
      g_licenseOk=true;
      g_licenseReason="Strategy Tester - license check skipped";
      return;
   }
   g_licenseOk=ValidateStcLicense(g_licenseReason);
   if(!g_licenseOk) Print("STC A license check failed: ",g_licenseReason);
}
double NormalizeVolume(double lots)
{
   double minv=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN),maxv=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MAX);
   double step=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP);
   if(step<=0) return 0;
   lots=MathMax(minv,MathMin(maxv,lots));
   lots=MathFloor(lots/step+1e-8)*step;
   int digits=2; if(step<0.01) digits=3; if(step<0.001) digits=4;
   return NormalizeDouble(lots,digits);
}
bool OpenPosition(const bool buy)
{
   MqlTick tick; if(!SymbolInfoTick(g_symbol,tick)) return false;
   double sl=buy?g_candleLow:g_candleHigh;
   if((buy && sl>=tick.ask) || (!buy && sl<=tick.bid)) { Print("STC A: computed stop-loss is on the wrong side of market."); return false; }
   double vol=NormalizeVolume(InpLotSize); if(vol<=0) return false;
   trade.SetExpertMagicNumber(InpMagicNumber); trade.SetDeviationInPoints(InpDeviationPoints);
   bool ok=buy?trade.Buy(vol,g_symbol,0,NormalizeDouble(sl,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS)),0,"STC A"):trade.Sell(vol,g_symbol,0,NormalizeDouble(sl,(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS)),0,"STC A");
   if(!ok) Print("STC A order failed: ",trade.ResultRetcodeDescription());
   return ok;
}
void UpdateOpenTarget()
{
   if(InpTargetPoints<=0 || g_targetHit) return;
   ulong ticket; if(!SelectOwnPosition(ticket)) return;
   double entry=PositionGetDouble(POSITION_PRICE_OPEN), mark=PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?SymbolInfoDouble(g_symbol,SYMBOL_BID):SymbolInfoDouble(g_symbol,SYMBOL_ASK);
   double move=PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?mark-entry:entry-mark;
   if(g_realizedPoints+move>=InpTargetPoints)
   {
      if(CloseOwnPositions())
      {
         bool notify=!g_targetHit;
         g_targetHit=true; g_dayFinished=true; SaveState(); Print("STC A session target reached.");
         if(notify) SendTelegramAlert("TimeCandle EA: session target reached | "+g_symbol+" | "+EnumToString(InpSignalTimeframe));
      }
   }
}
void Process()
{
   datetime now=TimeTradeServer(); if(now<=0) now=TimeCurrent();
   if(MQLInfoInteger(MQL_TESTER))
   {
      g_lastLicenseCheck=now;
      RefreshLicenseStatus();
   }
   else if(g_lastLicenseCheck==0 || now-g_lastLicenseCheck>=60)
   {
      g_lastLicenseCheck=now;
      RefreshLicenseStatus();
   }
   int today=DateKey(now);
   if(today!=g_dayKey)
   {
      if(InpRepeatDaily) ResetDay(today);
      else { g_dayFinished=true; SaveState(); }
   }
   if(IsEndReached(now))
   {
      CloseOwnPositions(); g_dayFinished=true; SaveState();
   }
   UpdateOpenTarget();
   if(!g_haveCandle && !g_dayFinished) ReadSignalCandle(now-(MinuteOfDay(now)*60));
   if(!g_licenseOk || g_dayFinished || !g_haveCandle || !TerminalInfoInteger(TERMINAL_CONNECTED) || !TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
   {
      ShowChartStatus();
      return;
   }
   MqlTick tick;
   if(!SymbolInfoTick(g_symbol,tick)) { ShowChartStatus(); return; }
   if(InpEntryMode==STC_RETEST)
   {
      MqlRates closed[]; ArraySetAsSeries(closed,true);
      if(CopyRates(g_symbol,InpSignalTimeframe,1,1,closed)==1 && closed[0].time>g_candleTime)
      {
         if(closed[0].close>g_candleHigh) g_buyArmed=true;
         if(closed[0].close<g_candleLow) g_sellArmed=true;
         SaveState();
      }
      if(CanEnter() && g_buyArmed && tick.ask<=g_candleHigh && tick.ask>=g_candleLow) { if(OpenPosition(true)) g_buyArmed=false; }
      else if(CanEnter() && g_sellArmed && tick.bid>=g_candleLow && tick.bid<=g_candleHigh) { if(OpenPosition(false)) g_sellArmed=false; }
   }
   else if(CanEnter())
   {
      if(g_prevAsk>0 && g_prevAsk<=g_candleHigh && tick.ask>g_candleHigh) OpenPosition(true);
      else if(g_prevBid>0 && g_prevBid>=g_candleLow && tick.bid<g_candleLow) OpenPosition(false);
   }
   g_prevBid=tick.bid; g_prevAsk=tick.ask;
   ShowChartStatus();
}
int OnInit()
{
   LoadTelegramConfig();
   g_symbol=InpTradeSymbol==""?_Symbol:InpTradeSymbol;
   if(InpTradeSymbol!="" && !SymbolSelect(g_symbol,true))
   {
      Print("STC A could not select the configured symbol: ",g_symbol);
      return INIT_FAILED;
   }
   if(!ParseClock(InpStartTime,g_startMinute) || !ParseClock(InpEndTime,g_endMinute) || g_startMinute>=g_endMinute)
      { Print("Start/End must be valid HH:MM values and Start must precede End."); return INIT_PARAMETERS_INCORRECT; }
   if(InpLotSize<=0 || InpMaxCandleRange<0 || InpTargetPoints<0 || InpMaxSLsAllowed<0)
      return INIT_PARAMETERS_INCORRECT;
   string login=(string)AccountInfoInteger(ACCOUNT_LOGIN);
   g_statePrefix="STCA."+login+"."+(string)InpMagicNumber+"."+g_symbol+".";
   RefreshLicenseStatus();
   datetime now=TimeTradeServer(); if(now<=0) now=TimeCurrent(); g_dayKey=DateKey(now);
   g_lastLicenseCheck=now;
   if(!LoadState()) ResetDay(g_dayKey);
   trade.SetExpertMagicNumber(InpMagicNumber); trade.SetDeviationInPoints(InpDeviationPoints);
   g_eaActive=true;
   EventSetTimer(1); Process(); return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { g_eaActive=false; EventKillTimer(); Comment(""); SaveState(); }
void OnTick() { Process(); }
void OnTimer() { Process(); }
void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
{
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD || trans.deal==0 || !HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=g_symbol || (ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagicNumber) return;
   long entry=HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   if(entry==DEAL_ENTRY_OUT || entry==DEAL_ENTRY_OUT_BY)
   {
      long why=HistoryDealGetInteger(trans.deal,DEAL_REASON);
      if(why==DEAL_REASON_SL)
      {
         g_slCount++; SaveState();
         if(InpMaxSLsAllowed>0 && g_slCount>=InpMaxSLsAllowed)
         {
            Print("STC A stopped: Max SL Hit (",g_slCount,").");
            SendTelegramAlert("TimeCandle EA: Max SL limit reached | "+g_symbol+" | "+EnumToString(InpSignalTimeframe)+" | SL Hit: "+(string)g_slCount+" / "+(string)InpMaxSLsAllowed+" | New entries stopped");
         }
      }
      double profit=HistoryDealGetDouble(trans.deal,DEAL_PROFIT);
      if(profit!=0)
      {
         double tickSize=SymbolInfoDouble(g_symbol,SYMBOL_TRADE_TICK_SIZE),tickValue=SymbolInfoDouble(g_symbol,SYMBOL_TRADE_TICK_VALUE);
         if(tickSize>0 && tickValue>0 && HistoryDealGetDouble(trans.deal,DEAL_VOLUME)>0)
            g_realizedPoints+=profit/HistoryDealGetDouble(trans.deal,DEAL_VOLUME)*tickSize/tickValue;
      }
      if(InpTargetPoints>0 && g_realizedPoints>=InpTargetPoints && !g_targetHit)
      {
         CloseOwnPositions(); g_targetHit=true; g_dayFinished=true; Print("STC A session target reached from realized exits.");
         SendTelegramAlert("TimeCandle EA: session target reached | "+g_symbol+" | "+EnumToString(InpSignalTimeframe));
      }
      SaveState();
   }
}
