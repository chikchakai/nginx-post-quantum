#!/bin/bash
# Swap the running nginx for the post-quantum build (build_nginx_pq.sh) without downtime (USR2 binary upgrade),
# turn on X25519MLKEM768 and put the Ubuntu packages on hold so apt does not bring the old binary back.
# Expects /root/pq-nginx/out/{nginx,ngx_stream_module.so,SHA256SUMS}. Ubuntu originals: /root/pq-nginx/backup.
# Usage (root): install_nginx_pq.sh            install
#               install_nginx_pq.sh rollback   Ubuntu binary, module and nginx.conf back, packages unheld
set -euo pipefail
W=/root/pq-nginx; O=$W/out; B=$W/backup
M=/usr/lib/nginx/modules/ngx_stream_module.so
CONF=/etc/nginx/nginx.conf
CURVE='ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;  # post-quantum TLS: needs nginx built with OpenSSL 3.5 (/root/pq-nginx)'
PKGS="nginx nginx-common"; dpkg -s libnginx-mod-stream >/dev/null 2>&1 && PKGS="$PKGS libnginx-mod-stream"

swap() { install -m "$3" "$1" "$2.pq-tmp" && mv -f "$2.pq-tmp" "$2"; }  # rename: running processes keep the old inode

# An old master lives while its workers hold long connections (websockets: days), and while it lives the new
# master ignores USR2. Fast-stop it: only those old connections drop, the clients reconnect to the new master.
finish_old() {
  local p; p=$(cat /run/nginx.pid.oldbin 2>/dev/null) || return 0
  kill -0 "$p" 2>/dev/null || return 0
  kill -TERM "$p"
  for _ in $(seq 40); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.25; done
  echo "old master $p did not exit"; return 1
}

upgrade() {  # USR2: new master on the new binary, old one gets 60 s to finish its connections
  local old new=""
  finish_old
  old=$(cat /run/nginx.pid)
  kill -USR2 "$old"
  for _ in $(seq 40); do
    sleep 0.25
    if [ -f /run/nginx.pid.oldbin ]; then new=$(cat /run/nginx.pid 2>/dev/null || true); [ -n "$new" ] && [ "$new" != "$old" ] && kill -0 "$new" 2>/dev/null && break; fi
    new=""
  done
  [ -n "$new" ] || { echo "new master did not start, old one keeps serving; see /var/log/nginx/error.log"; return 1; }
  sleep 2; kill -QUIT "$old"
  for _ in $(seq 60); do kill -0 "$old" 2>/dev/null || break; sleep 1; done
  finish_old || true
  systemctl reload nginx   # makes systemd re-read nginx.pid and follow the new master
  echo "master $old -> $new, systemd $(systemctl show -p MainPID nginx)"
}

if [ "${1:-}" = rollback ]; then
  swap $B/nginx /usr/sbin/nginx 755
  [ -f $B/ngx_stream_module.so ] && swap $B/ngx_stream_module.so $M 644
  sed -i '/X25519MLKEM768/d' $CONF   # only lines with the hybrid group: later edits of nginx.conf stay
  /usr/sbin/nginx -t || { echo "Ubuntu binary fails on the current config: running nginx untouched, fix and rerun"; exit 1; }
  upgrade
  apt-mark unhold $PKGS
  exit
fi

cd $O && sha256sum -c --quiet SHA256SUMS
mkdir -p $B
if [ ! -f $B/nginx ]; then
  grep -q "built with OpenSSL 3.0" <<<"$(/usr/sbin/nginx -V 2>&1)" || { echo "installed nginx is not Ubuntu's, nothing to back up"; exit 1; }
  cp -p /usr/sbin/nginx $B/nginx
fi
[ -f $B/nginx.conf ] || cp -p $CONF $B/nginx.conf
[ -f $M ] && { [ -f $B/ngx_stream_module.so ] || cp -p $M $B/; }

# 1. New binary on the current config + the curve line, before touching anything live.
[ -z "$(ls /etc/nginx/modules-enabled/ | grep -v '^50-mod-stream.conf$')" ] || { echo "unknown module in modules-enabled, not built"; exit 1; }
addcurve() { grep -q X25519MLKEM768 "$1" || sed -i "0,/^http {/s||http {\n\t$CURVE|" "$1"; grep -q X25519MLKEM768 "$1"; }
T=/etc/nginx/nginx.pq-test.conf   # in /etc/nginx so relative includes resolve the same way
trap 'rm -f $T' EXIT
L=""; [ -e /etc/nginx/modules-enabled/50-mod-stream.conf ] && L="load_module $O/ngx_stream_module.so;"
cp $CONF $T && addcurve $T && sed -i "s#^include /etc/nginx/modules-enabled/\*.conf;#$L#" $T
$O/nginx -t -c $T || { rm -f $T; exit 1; }
rm -f $T

# 2. Files in place, curve on, check with the real paths, then switch masters.
swap $O/nginx /usr/sbin/nginx 755
[ -f $M ] && swap $O/ngx_stream_module.so $M 644
addcurve $CONF
if ! /usr/sbin/nginx -t; then
  swap $B/nginx /usr/sbin/nginx 755; [ -f $B/ngx_stream_module.so ] && swap $B/ngx_stream_module.so $M 644; sed -i '/X25519MLKEM768/d' $CONF
  echo "config test failed, files restored"; exit 1
fi
upgrade
apt-mark hold $PKGS
/usr/sbin/nginx -V 2>&1 | sed -n 3p
