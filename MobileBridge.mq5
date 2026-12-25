#property strict
#include <Trade\Trade.mqh>

input string InpHost   = "127.0.0.1";
input int    InpPort   = 9000;
input double InpMaxLot = 5.0;

CTrade trade;
int sock = INVALID_HANDLE;

int OnInit() {
   EventSetMillisecondTimer(300);
   ConnectSocket();
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason) {
   EventKillTimer();
   if(sock != INVALID_HANDLE) SocketClose(sock);
}

void ConnectSocket() {
   if(sock != INVALID_HANDLE) SocketClose(sock);
   sock = SocketCreate();
   if(sock != INVALID_HANDLE && !SocketConnect(sock, InpHost, InpPort, 1000)) {
      SocketClose(sock);
      sock = INVALID_HANDLE;
   }
}

void SendLine(string msg) {
   if(sock == INVALID_HANDLE) return;
   uchar data[];
   int len = StringToCharArray(msg + "\n", data, 0, WHOLE_ARRAY, CP_UTF8) - 1;
   if(SocketSend(sock, data, len) <= 0) {
      SocketClose(sock);
      sock = INVALID_HANDLE;
   }
}

double NormalizeVolume(string sym, double rawLots) {
   double minVol  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxVol  = MathMin(SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX), InpMaxLot);
   double stepVol = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(stepVol <= 0) stepVol = 0.01;
   double clamped = MathMax(minVol, MathMin(maxVol, rawLots));
   double steps   = MathFloor(clamped / stepVol + 1e-8);
   return NormalizeDouble(steps * stepVol, 4);
}

string BuildPositionsJson() {
   string items = "";
   int total = PositionsTotal();
   for(int i = 0; i < total; i++) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      string sym   = PositionGetString(POSITION_SYMBOL);
      int digits   = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      long pType   = PositionGetInteger(POSITION_TYPE);
      string side  = (pType == POSITION_TYPE_BUY) ? "BUY" : "SELL";
      double vol   = PositionGetDouble(POSITION_VOLUME);
      double openP = PositionGetDouble(POSITION_PRICE_OPEN);
      double curP  = PositionGetDouble(POSITION_PRICE_CURRENT);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);
      double pnl   = PositionGetDouble(POSITION_PROFIT);

      string entry = StringFormat(
         "{\"ticket\":%I64u,\"symbol\":\"%s\",\"side\":\"%s\",\"lots\":%.2f,\"open\":%.*f,\"current\":%.*f,\"sl\":%.*f,\"tp\":%.*f,\"pnl\":%.2f}",
         ticket, sym, side, vol, digits, openP, digits, curP, digits, sl, digits, tp, pnl
      );
      if(items != "") items += ",";
      items += entry;
   }
   return "[" + items + "]";
}

void OnTimer() {
   if(sock == INVALID_HANDLE) {
      ConnectSocket();
      return;
   }

   string status = StringFormat(
      "{\"type\":\"status\",\"broker\":\"%s\",\"login\":%I64d,\"balance\":%.2f,\"equity\":%.2f,\"margin_free\":%.2f,\"positions\":%s}",
      AccountInfoString(ACCOUNT_COMPANY),
      AccountInfoInteger(ACCOUNT_LOGIN),
      AccountInfoDouble(ACCOUNT_BALANCE),
      AccountInfoDouble(ACCOUNT_EQUITY),
      AccountInfoDouble(ACCOUNT_MARGIN_FREE),
      BuildPositionsJson()
   );
   SendLine(status);

   uint readable = SocketIsReadable(sock);
   if(readable > 0) {
      uchar buf[];
      int read = SocketRead(sock, buf, readable, 100);
      if(read > 0) {
         string raw = CharArrayToString(buf, 0, read, CP_UTF8);
         string lines[];
         int count = StringSplit(raw, '\n', lines);
         for(int i = 0; i < count; i++) {
            if(StringLen(lines[i]) > 2) HandleCommand(lines[i]);
         }
      }
   }
}

void HandleCommand(string cmd) {
   // Format: ACTION|SYMBOL|LOTS|SL_VAL|TP_VAL|TICKET|IS_PRICE
   string p[];
   if(StringSplit(cmd, '|', p) < 7) return;

   string action = p[0];
   string sym    = (p[1] == "" ? _Symbol : p[1]);
   double rawLot = StringToDouble(p[2]);
   double slVal  = StringToDouble(p[3]);
   double tpVal  = StringToDouble(p[4]);
   ulong ticket  = (ulong)StringToInteger(p[5]);
   bool isPrice  = (StringToInteger(p[6]) == 1);

   if(action == "CLOSE_ALL") {
      for(int i = PositionsTotal() - 1; i >= 0; i--) {
         ulong t = PositionGetTicket(i);
         if(t > 0) trade.PositionClose(t);
      }
      SendLine("{\"type\":\"ack\",\"msg\":\"Closed all positions\"}");
      return;
   }

   if(action == "CLOSE_TICKET" && ticket > 0) {
      bool ok = trade.PositionClose(ticket);
      SendLine(StringFormat("{\"type\":\"ack\",\"ok\":%s,\"msg\":\"Close %I64u\"}", ok ? "true" : "false", ticket));
      return;
   }

   if(action == "MODIFY" && ticket > 0) {
      if(!PositionSelectByTicket(ticket)) {
         SendLine("{\"type\":\"ack\",\"ok\":false,\"msg\":\"Ticket not found\"}");
         return;
      }
      string posSym = PositionGetString(POSITION_SYMBOL);
      int digits    = (int)SymbolInfoInteger(posSym, SYMBOL_DIGITS);
      double newSl  = (slVal > 0) ? NormalizeDouble(slVal, digits) : 0.0;
      double newTp  = (tpVal > 0) ? NormalizeDouble(tpVal, digits) : 0.0;
      bool ok       = trade.PositionModify(ticket, newSl, newTp);
      SendLine(StringFormat("{\"type\":\"ack\",\"ok\":%s,\"msg\":\"Modified %I64u\"}", ok ? "true" : "false", ticket));
      return;
   }

   if(!SymbolSelect(sym, true)) {
      SendLine(StringFormat("{\"type\":\"ack\",\"ok\":false,\"msg\":\"Unknown symbol %s\"}", sym));
      return;
   }

   double lots  = NormalizeVolume(sym, rawLot);
   double point = SymbolInfoDouble(sym, SYMBOL_POINT);
   int digits   = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);

   if(action == "BUY") {
      double ask = SymbolInfoDouble(sym, SYMBOL_ASK);
      double sl  = (slVal <= 0) ? 0 : NormalizeDouble(isPrice ? slVal : ask - slVal * point, digits);
      double tp  = (tpVal <= 0) ? 0 : NormalizeDouble(isPrice ? tpVal : ask + tpVal * point, digits);
      bool ok    = trade.Buy(lots, sym, ask, sl, tp, "MobileBridge");
      SendLine(StringFormat("{\"type\":\"ack\",\"ok\":%s,\"msg\":\"BUY %s %.2f\"}", ok ? "true" : "false", sym, lots));
   }
   else if(action == "SELL") {
      double bid = SymbolInfoDouble(sym, SYMBOL_BID);
      double sl  = (slVal <= 0) ? 0 : NormalizeDouble(isPrice ? slVal : bid + slVal * point, digits);
      double tp  = (tpVal <= 0) ? 0 : NormalizeDouble(isPrice ? tpVal : bid - tpVal * point, digits);
      bool ok    = trade.Sell(lots, sym, bid, sl, tp, "MobileBridge");
      SendLine(StringFormat("{\"type\":\"ack\",\"ok\":%s,\"msg\":\"SELL %s %.2f\"}", ok ? "true" : "false", sym, lots));
   }
}
