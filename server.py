import asyncio
import json
import os
from fastapi import FastAPI, WebSocket, WebSocketDisconnect, HTTPException, Header
from fastapi.responses import HTMLResponse
import uvicorn

API_TOKEN = os.getenv("CONTROLLER_TOKEN", "change-me-strong-token")
DEFAULT_SYMBOLS = [
    s.strip() for s in os.getenv("MT5_SYMBOLS", "EURUSD,GBPUSD,XAUUSD,US30").split(",") if s.strip()
]

app = FastAPI()
mt5_writer: asyncio.StreamWriter | None = None
mobile_clients: set[WebSocket] = set()
latest_status: dict = {
    "type": "status",
    "connected": False,
    "symbols": DEFAULT_SYMBOLS,
    "positions": [],
}

async def handle_mt5_client(reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
    global mt5_writer, latest_status
    mt5_writer = writer
    try:
        while True:
            line = await reader.readline()
            if not line:
                break
            text = line.decode("utf-8", errors="ignore").strip()
            if not text:
                continue
            data = json.loads(text)
            data["connected"] = True
            data["symbols"] = DEFAULT_SYMBOLS
            if data.get("type") == "status":
                latest_status = data
            await broadcast_to_phones(json.dumps(data))
    except Exception:
        pass
    finally:
        mt5_writer = None
        latest_status["connected"] = False
        await broadcast_to_phones(json.dumps(latest_status))

async def broadcast_to_phones(message: str):
    dead = []
    for ws in mobile_clients:
        try:
            await ws.send_text(message)
        except Exception:
            dead.append(ws)
    for ws in dead:
        mobile_clients.discard(ws)

def format_mt5_cmd(payload: dict) -> bytes:
    action = str(payload.get("action", "")).upper().strip()
    symbol = str(payload.get("symbol", "")).strip()
    lots = float(payload.get("lots", 0.01))
    sl_val = float(payload.get("sl", 0))
    tp_val = float(payload.get("tp", 0))
    ticket = int(payload.get("ticket", 0))
    is_price = 1 if payload.get("is_price") else 0
    return f"{action}|{symbol}|{lots}|{sl_val}|{tp_val}|{ticket}|{is_price}\n".encode("utf-8")

@app.on_event("startup")
async def start_tcp_bridge():
    server = await asyncio.start_server(handle_mt5_client, "127.0.0.1", 9000)
    asyncio.create_task(server.serve_forever())

@app.get("/api/state")
async def get_state(x_token: str = Header(default="")):
    if x_token != API_TOKEN:
        raise HTTPException(status_code=401, detail="Invalid token")
    return latest_status

@app.post("/api/command")
async def rest_command(payload: dict, x_token: str = Header(default="")):
    if x_token != API_TOKEN:
        raise HTTPException(status_code=401, detail="Invalid token")
    if mt5_writer is None:
        raise HTTPException(status_code=503, detail="MT5 bridge offline")
    mt5_writer.write(format_mt5_cmd(payload))
    await mt5_writer.drain()
    return {"ok": True, "sent": payload}

@app.websocket("/ws")
async def websocket_endpoint(ws: WebSocket, token: str = ""):
    if token != API_TOKEN:
        await ws.close(code=1008)
        return
    await ws.accept()
    mobile_clients.add(ws)
    await ws.send_text(json.dumps(latest_status))
    try:
        while True:
            raw = await ws.receive_text()
            payload = json.loads(raw)
            if mt5_writer is not None:
                mt5_writer.write(format_mt5_cmd(payload))
                await mt5_writer.drain()
    except WebSocketDisconnect:
        mobile_clients.discard(ws)

@app.get("/", response_class=HTMLResponse)
async def mobile_ui():
    return """
<!doctype html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>MT5 Multi-Symbol Controller</title>
  <style>
    body { font-family: -apple-system, sans-serif; background: #0f1115; color: #f1f5f9; padding: 14px; max-width: 520px; margin: auto; }
    input, select, button { width: 100%; padding: 11px; margin: 5px 0; border-radius: 8px; border: 1px solid #2a3140; font-size: 15px; box-sizing: border-box; }
    input, select { background: #181c24; color: #fff; }
    button { border: none; font-weight: 600; cursor: pointer; }
    .row { display: flex; gap: 8px; }
    .buy { background: #16a34a; color: #fff; }
    .sell { background: #dc2626; color: #fff; }
    .warn { background: #d97706; color: #fff; }
    .muted { background: #334155; color: #fff; }
    .card { background: #181c24; padding: 12px; border-radius: 10px; margin-bottom: 12px; border: 1px solid #252b38; }
    .pos-item { background: #12151c; padding: 10px; border-radius: 8px; margin-top: 8px; border-left: 3px solid #3b82f6; }
    .pos-head { display: flex; justify-content: space-between; font-weight: 600; margin-bottom: 6px; }
    .green { color: #4ade80; } .red { color: #f87171; }
    small { color: #94a3b8; }
  </style>
</head>
<body>
  <div class="card">
    <div id="conn">Offline</div>
    <small id="acct">Connect with your controller token</small>
    <div class="row" style="margin-top:8px;">
      <input id="token" type="password" placeholder="Controller Token">
      <button class="muted" style="max-width:110px;" onclick="connect()">Connect</button>
    </div>
  </div>

  <div class="card">
    <div class="row">
      <select id="preset" onchange="document.getElementById('symbol').value=this.value"></select>
      <input id="symbol" value="EURUSD" placeholder="Custom Symbol">
    </div>
    <div class="row">
      <input id="lots" type="number" step="0.01" value="0.01" placeholder="Lots">
      <input id="sl" type="number" step="any" value="200" placeholder="SL (pts)">
      <input id="tp" type="number" step="any" value="400" placeholder="TP (pts)">
    </div>
    <div class="row">
      <button class="buy" onclick="sendOrder('BUY')">BUY</button>
      <button class="sell" onclick="sendOrder('SELL')">SELL</button>
    </div>
    <div id="ack" style="margin-top:6px;"><small>Ready</small></div>
  </div>

  <div class="card">
    <div style="display:flex; justify-content:space-between; align-items:center;">
      <strong>Open Positions (<span id="posCount">0</span>)</strong>
      <button class="warn" style="width:auto; padding:6px 12px;" onclick="sendRaw({action:'CLOSE_ALL'})">Close All</button>
    </div>
    <div id="positions"></div>
  </div>

  <script>
    let ws;
    let symbolsLoaded = false;

    function connect() {
      const proto = location.protocol === 'https:' ? 'wss' : 'ws';
      const tok = encodeURIComponent(document.getElementById('token').value);
      ws = new WebSocket(`${proto}://${location.host}/ws?token=${tok}`);
      ws.onmessage = (e) => {
        const d = JSON.parse(e.data);
        if (d.type === 'ack') {
          document.getElementById('ack').innerHTML = `<small>${d.msg}</small>`;
        }
        if (d.type === 'status') {
          document.getElementById('conn').innerHTML = d.connected
            ? `<span class="green">ONLINE</span> · ${d.broker || 'MT5'} (${d.login || ''})`
            : `<span class="red">MT5 OFFLINE</span>`;
          document.getElementById('acct').innerText =
            `Bal: ${d.balance ?? '-'} | Eq: ${d.equity ?? '-'} | Free: ${d.margin_free ?? '-'}`;

          if (!symbolsLoaded && Array.isArray(d.symbols)) {
            const sel = document.getElementById('preset');
            sel.innerHTML = d.symbols.map(s => `<option value="${s}">${s}</option>`).join('');
            if (d.symbols[0]) document.getElementById('symbol').value = d.symbols[0];
            symbolsLoaded = true;
          }
          renderPositions(d.positions || []);
        }
      };
    }

    function sendRaw(obj) {
      if (!ws || ws.readyState !== 1) return alert('Connect first');
      ws.send(JSON.stringify(obj));
    }

    function sendOrder(action) {
      sendRaw({
        action,
        symbol: document.getElementById('symbol').value.trim(),
        lots: parseFloat(document.getElementById('lots').value || '0.01'),
        sl: parseFloat(document.getElementById('sl').value || '0'),
        tp: parseFloat(document.getElementById('tp').value || '0'),
        is_price: false
      });
    }

    function modifyTicket(ticket) {
      const sl = parseFloat(document.getElementById(`sl_${ticket}`).value || '0');
      const tp = parseFloat(document.getElementById(`tp_${ticket}`).value || '0');
      sendRaw({ action: 'MODIFY', ticket, sl, tp, is_price: true });
    }

    function renderPositions(list) {
      document.getElementById('posCount').innerText = list.length;
      const box = document.getElementById('positions');
      if (!list.length) {
        box.innerHTML = '<small>No open positions</small>';
        return;
      }
      box.innerHTML = list.map(p => `
        <div class="pos-item">
          <div class="pos-head">
            <span>${p.symbol} · ${p.side} ${p.lots}</span>
            <span class="${p.pnl >= 0 ? 'green' : 'red'}">${p.pnl.toFixed(2)}</span>
          </div>
          <small>#${p.ticket} | Open: ${p.open} | Now: ${p.current}</small>
          <div class="row" style="margin-top:6px;">
            <input id="sl_${p.ticket}" type="number" step="any" value="${p.sl}" placeholder="SL Price">
            <input id="tp_${p.ticket}" type="number" step="any" value="${p.tp}" placeholder="TP Price">
          </div>
          <div class="row">
            <button class="muted" onclick="modifyTicket(${p.ticket})">Update SL/TP</button>
            <button class="sell" onclick="sendRaw({action:'CLOSE_TICKET', ticket:${p.ticket}})">Close</button>
          </div>
        </div>
      `).join('');
    }
  </script>
</body>
</html>
"""

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=int(os.getenv("PORT", "8080")))
