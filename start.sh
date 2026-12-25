#!/usr/bin/env bash
set -e

mkdir -p /opt/mt5/Config /opt/mt5/MQL5/Experts

cat <<EOF > /opt/mt5/Config/common.ini
[Common]
Login=${MT5_LOGIN}
Password=${MT5_PASSWORD}
Server=${MT5_SERVER}
KeepPrivate=1
NewsEnable=0
CertInstall=1
ProxyEnable=0
EOF

cat <<EOF > /opt/mt5/Config/startup.ini
[Experts]
AllowLiveTrading=1
AllowDllImport=0
Enabled=1

[StartUp]
Expert=MobileBridge
Symbol=${MT5_DEFAULT_SYMBOL:-EURUSD}
Period=M15
EOF

# Start virtual display
Xvfb :99 -screen 0 1024x768x16 &
export DISPLAY=:99

# Start FastAPI/WebSocket server in background
python3 /app/server.py &

# Launch MT5 under Wine and keep container alive
exec wine /opt/mt5/terminal64.exe /portable /config:Z:\\opt\\mt5\\Config\\startup.ini
