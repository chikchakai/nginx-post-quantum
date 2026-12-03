#!/bin/bash
# End-to-end test: build, install, check, rollback, install again, with requests running the whole time.
# Only for a disposable Ubuntu 24.04 with systemd (CI): it replaces the default nginx site. WITH_STREAM=1 adds the stream module.
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
W=/root/pq-nginx
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nginx openssl build-essential dpkg-dev libpcre2-dev zlib1g-dev curl gnupg >/dev/null   # README prerequisites + nginx
[ -z "${WITH_STREAM:-}" ] || apt-get install -y -qq libnginx-mod-stream >/dev/null

# Test site with a self-signed certificate that the checks trust through SSL_CERT_FILE.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=pq.test \
  -addext subjectAltName=DNS:pq.test -keyout /etc/nginx/pq.test.key -out /etc/nginx/pq.test.crt 2>/dev/null
rm -f /etc/nginx/sites-enabled/*
echo 'server { listen 443 ssl; server_name pq.test; ssl_certificate /etc/nginx/pq.test.crt; ssl_certificate_key /etc/nginx/pq.test.key; location / { return 200 "ok\n"; } }' \
  > /etc/nginx/sites-enabled/pq.test
systemctl restart nginx
cp /etc/nginx/nginx.conf /root/nginx.conf.before
export SSL_CERT_FILE=/etc/nginx/pq.test.crt IPS=127.0.0.1

"$D/build_nginx_pq.sh"

# New connections one after another until the end: none may fail while the binaries are swapped.
( while :; do curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 --resolve pq.test:443:127.0.0.1 https://pq.test/ || true; done ) > /root/traffic.log &
LOOP=$!; trap 'kill $LOOP 2>/dev/null || true' EXIT

state() {  # state <label> <pq|classic>: what the server must negotiate, and that systemd follows the live master
  echo "== $1"
  local out; out=$("$D/check_pq.sh" pq.test || true); echo "$out"
  grep -q '^ok .* X25519 *X25519$' <<<"$out" || { echo "classic X25519 client broken"; exit 1; }
  if [ "$2" = pq ]; then
    grep -q '^ok .* X25519MLKEM768 *X25519MLKEM768$' <<<"$out" || { echo "expected X25519MLKEM768"; exit 1; }
    grep -q 'built with OpenSSL 3\.5' <<<"$(/usr/sbin/nginx -V 2>&1)" || { echo "expected the OpenSSL 3.5 build"; exit 1; }
    grep -qx nginx <<<"$(apt-mark showhold)" || { echo "nginx is not on hold"; exit 1; }
  else
    grep -q '^FAIL .* X25519MLKEM768 ' <<<"$out" || { echo "stock nginx must not negotiate X25519MLKEM768"; exit 1; }
    grep -q 'built with OpenSSL 3\.0' <<<"$(/usr/sbin/nginx -V 2>&1)" || { echo "expected the Ubuntu binary"; exit 1; }
    ! grep -q nginx <<<"$(apt-mark showhold)" || { echo "packages still on hold"; exit 1; }
    cmp /etc/nginx/nginx.conf /root/nginx.conf.before || { echo "nginx.conf differs from the original"; exit 1; }
  fi
  curl -s --tls-max 1.2 --resolve pq.test:443:127.0.0.1 https://pq.test/ | grep -qx ok || { echo "TLS 1.2 client broken"; exit 1; }
  [ "$(systemctl show -p MainPID --value nginx)" = "$(cat /run/nginx.pid)" ] || { echo "systemd lost the nginx master"; exit 1; }
  [ ! -e /run/nginx.pid.oldbin ] || { echo "old master still alive"; exit 1; }
}

state "stock Ubuntu nginx" classic
"$D/install_nginx_pq.sh";          state "after install" pq
"$D/install_nginx_pq.sh" rollback; state "after rollback" classic
"$D/install_nginx_pq.sh";          state "after second install" pq
[ -z "${WITH_STREAM:-}" ] || cmp $W/out/ngx_stream_module.so /usr/lib/nginx/modules/ngx_stream_module.so

kill $LOOP; wait $LOOP 2>/dev/null || true
total=$(wc -l < /root/traffic.log); failed=$(grep -vc '^200$' /root/traffic.log || true)
echo "== requests during the whole run: $total, failed: $failed"
[ "$total" -gt 100 ] || { echo "the request loop did not run"; exit 1; }
[ "$failed" = 0 ] || { echo "requests failed during a swap"; exit 1; }
echo "ALL OK"
