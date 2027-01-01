#!/bin/bash
# Live check of the service and the wall. Needs root, TUN and nftables. Everything happens in two network
# namespaces, so the network of this computer is not touched. Usage: live.sh <folder with the service, the stand-in app and engines/>
set -u
APP="$1"; HERE="$(cd "$(dirname "$0")" && pwd)"; T="$(mktemp -d)"; BAD=0
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
[ -e /var/lib/bubblezip ] && { echo "Bubble Zip is installed here: run this on a clean machine" >&2; exit 2; }
getent passwd bubblezip >/dev/null || useradd --system --user-group --no-create-home --shell /usr/sbin/nologin bubblezip
# udev opens the device to everyone; a container without udev does not.
chmod 666 /dev/net/tun
PC="ip netns exec bz-pc"; NET="ip netns exec bz-net"
SERVICE=""
cleanup() { [ -n "$SERVICE" ] && kill "$SERVICE" 2>/dev/null; sleep 1; pkill -F "$T/web.pid" 2>/dev/null; pkill -F "$T/socks.pid" 2>/dev/null; ip netns del bz-pc; ip netns del bz-net; rm -rf /var/lib/bubblezip /run/bubblezip "${T:?}"; } 2>/dev/null
trap cleanup EXIT
ip netns add bz-pc; ip netns add bz-net; ip link add wan netns bz-pc type veth peer name wan netns bz-net
ip -n bz-pc addr add 203.0.113.2/24 dev wan; ip -n bz-net addr add 203.0.113.1/24 dev wan
ip -n bz-net addr add 192.168.77.1/24 dev wan; ip -n bz-pc addr add 192.168.77.2/24 dev wan
for n in bz-pc bz-net; do ip -n $n link set lo up; ip -n $n link set wan up; done
ip -n bz-net addr add 198.51.100.10/32 dev lo; ip -n bz-pc route add default via 203.0.113.1
cat > "$T/web.py" <<'P'
import socket, threading, sys
def tcp(a, p):
    s = socket.create_server((a, p))
    while True:
        c, who = s.accept(); c.recv(999); b = who[0].encode(); c.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s" % (len(b), b)); c.close()
def udp(a, p):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind((a, p))
    while True: d, who = s.recvfrom(999); s.sendto(who[0].encode(), who)
for f, a, p in [(tcp, "198.51.100.10", 8000), (tcp, "192.168.77.1", 8080), (tcp, "192.168.77.1", 80), (udp, "198.51.100.10", 9999), (udp, "192.168.77.1", 53)]: threading.Thread(target=f, args=(a, p)).start()
P
echo '{"log":{"level":"error"},"inbounds":[{"type":"socks","listen":"203.0.113.1","listen_port":1080}],"outbounds":[{"type":"direct"}]}' > "$T/socks.json"
$NET python3 "$T/web.py" & echo $! > "$T/web.pid"; $NET "$APP/engines/sing-box" run -c "$T/socks.json" >/dev/null 2>&1 & echo $! > "$T/socks.pid"; sleep 2

DIRECT=203.0.113.2; PROXY=198.51.100.10 # the proxy and the site share a machine
c() { $PC curl -s -m4 "http://$1" || echo closed; }
py() { $PC python3 -c 'import urllib.request as u;print(u.build_opener(u.ProxyHandler({})).open("http://198.51.100.10:8000",timeout=4).read().decode())' 2>/dev/null || echo closed; }
udp() { $PC python3 -c "
import socket
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.settimeout(3)
try: s.sendto(b'x',('$1',$2));print(s.recv(99).decode())
except OSError: print('closed')"; }
app() { $PC "$APP/BubbleZip" "$@"; }
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$2', got '$3'"; BAD=1; fi; }
has() { case "$3" in *"$2"*) echo "ok    $1" ;; *) echo "FAIL  $1: no '$2' in '$3'"; BAD=1 ;; esac; }
start() { $PC "$APP/bubblezip-service" run & SERVICE=$!; for _ in $(seq 50); do [ -S /run/bubblezip/service.sock ] && return; sleep .1; done; }
up() { for _ in $(seq 100); do case "$(app status)" in *'"tunnel":true'*) return ;; esac; sleep .2; done; }
engine() { pgrep -u bubblezip -x sing-box; }

ok "before: direct" $DIRECT "$(c 198.51.100.10:8000)"
start
has "service answers the app" '"on":false' "$(app status)"
cp "$APP/BubbleZip" "$T/Other"; cp "$APP"/BubbleZip.* "$APP"/BubbleZip.Core.dll "$T/" 2>/dev/null
has "another program gets no answer" ERROR "$($PC "$T/Other" status 2>&1)"
has "a config that names a file is refused" ERROR "$(app evil)"
ok "  and the internet stays open" $DIRECT "$(c 198.51.100.10:8000)"

app start 203.0.113.1 1080 python3 >/dev/null; up
has "protection is on" '"wall":true' "$(app status)"
ok "curl goes through the proxy" $PROXY "$(c 198.51.100.10:8000)"
ok "python goes directly by its rule" $DIRECT "$(py)"
ok "UDP of python too" $DIRECT "$(udp 198.51.100.10 9999)"
ok "local network is open" 192.168.77.2 "$(c 192.168.77.1:8080)"
ok "the router's page is closed" closed "$(c 192.168.77.1:80)"
ok "the router's DNS is closed" closed "$(udp 192.168.77.1 53)"
ok "past the tunnel: closed" closed "$($PC curl -s -m4 --interface wan http://198.51.100.10:8000 || echo closed)"
ok "local proxy port" $PROXY "$($PC curl -s -m4 -x socks5://127.0.0.1:1088 http://198.51.100.10:8000)"
ok "sing-box is not root" bubblezip "$(ps -o user= -p "$(engine)")"
ok "nobody else can read the config" 600 "$(stat -c %a /var/lib/bubblezip/config.json)"

OLD=$(engine); kill -9 "$OLD"; SEEN=""
for _ in $(seq 12); do SEEN="$SEEN $($PC curl -s -m .4 http://198.51.100.10:8000)"; done # it comes back in a second
case "$SEEN" in *$DIRECT*) echo "FAIL  sing-box killed: the real address got out"; BAD=1 ;; *) echo "ok    sing-box killed: the real address never gets out" ;; esac
up; ok "sing-box came back by itself" $PROXY "$(c 198.51.100.10:8000)"
$PC nft flush ruleset; sleep 5
has "the wall comes back after nft flush ruleset" '"wall":true' "$(app status)"
ok "  and the tunnel still works" $PROXY "$(c 198.51.100.10:8000)"
app apply 203.0.113.1 1080 curl >/dev/null; up
ok "new rules: curl goes directly" $DIRECT "$(c 198.51.100.10:8000)"
ok "new rules: python goes through the proxy" $PROXY "$(py)"

kill -9 "$SERVICE"; pkill -9 -u bubblezip; sleep 1
ok "service killed: closed" closed "$(c 198.51.100.10:8000)"
$PC nft flush ruleset; $PC nft -f /var/lib/bubblezip/wall.nft
ok "restart of the computer: closed by the saved wall" closed "$(c 198.51.100.10:8000)"
start; up; ok "the service goes on by itself" $PROXY "$(py)"
kill "$SERVICE"; wait "$SERVICE" 2>/dev/null; sleep 1
ok "service stopped (an update): closed" closed "$(c 198.51.100.10:8000)"
ok "  and no engine is left" "" "$(engine)"
start; up
has "no internet through the proxy is said in words" ERROR "$(app start 203.0.113.1 1 python3 --check)"
ok "  and nothing leaks" closed "$(c 198.51.100.10:8000)"
app stop >/dev/null; ok "turned off: direct" $DIRECT "$(c 198.51.100.10:8000)"
ok "  nothing is left in the firewall" "" "$($PC nft list tables)"
[ -e /var/lib/bubblezip/wall.nft ] && { echo "FAIL  the saved wall is left"; BAD=1; }
app start 203.0.113.1 1080 python3 >/dev/null; up; kill "$SERVICE"; wait "$SERVICE" 2>/dev/null; SERVICE=""
$PC "$APP/bubblezip-service" off >/dev/null; ok "rescue command: direct" $DIRECT "$(c 198.51.100.10:8000)"
$PC "$APP/bubblezip-service" uninstall; ok "uninstall leaves no files" "" "$(ls -d /var/lib/bubblezip 2>/dev/null)"
[ $BAD = 0 ] && echo "ALL OK" || echo "THERE ARE FAILURES"; exit $BAD
