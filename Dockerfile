FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV WINEPREFIX=/root/.wine
ENV WINEARCH=win64

RUN dpkg --add-architecture i386 && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      wine64 wine32 xvfb xauth wget cabextract python3 python3-pip ca-certificates && \
    pip3 install --no-cache-dir fastapi uvicorn && \
    rm -rf /var/lib/apt/lists/*

# Download and silently install official MetaTrader 5 into /opt/mt5
RUN mkdir -p /opt/mt5 /tmp/mt5 && \
    wget -q -O /tmp/mt5/mt5setup.exe "https://mql5.com" && \
    xvfb-run -a wine /tmp/mt5/mt5setup.exe /auto && \
    sleep 12 && \
    cp -r "/root/.wine/drive_c/Program Files/MetaTrader 5/"* /opt/mt5/ && \
    rm -rf /tmp/mt5

WORKDIR /app
COPY server.py /app/server.py
COPY start.sh /app/start.sh
COPY MobileBridge.mq5 /opt/mt5/MQL5/Experts/MobileBridge.mq5

# Compile MobileBridge.mq5 -> MobileBridge.ex5 headlessly
RUN xvfb-run -a wine /opt/mt5/metaeditor64.exe \
      /compile:"Z:\\opt\\mt5\\MQL5\\Experts\\MobileBridge.mq5" \
      /log:"Z:\\opt\\mt5\\compile.log" ; \
    cat /opt/mt5/compile.log || true ; \
    test -f /opt/mt5/MQL5/Experts/MobileBridge.ex5

RUN chmod +x /app/start.sh

EXPOSE 8080
CMD ["/app/start.sh"]
