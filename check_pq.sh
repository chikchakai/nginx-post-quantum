#!/bin/bash
# Post-quantum TLS check for any site: every name must negotiate X25519MLKEM768 when the client offers only it,
# and still work for an old client that offers only X25519. Needs an OpenSSL >= 3.5 client:
# OPENSSL=/path/to/openssl, else the one build_nginx_pq.sh leaves in /root/pq-nginx/out, else `openssl` from PATH.
# Usage: check_pq.sh name ...                                connect by DNS
#        IPS="192.0.2.1 192.0.2.2" check_pq.sh name ...      every name through every entry point (PORT=443)
O=${OPENSSL:-$([ -x /root/pq-nginx/out/openssl ] && echo /root/pq-nginx/out/openssl || echo openssl)}
[ $# -gt 0 ] || { sed -n '2,6p' "$0"; exit 2; }
$O version | grep -qE '^OpenSSL (3\.[5-9]|[4-9])' || { echo "$O is $($O version 2>&1): need OpenSSL >= 3.5"; exit 2; }
bad=0
for n in "$@"; do for ip in ${IPS:-$n}; do for g in X25519MLKEM768 X25519; do
  r=$(timeout 15 $O s_client -connect $ip:${PORT:-443} -servername $n -groups $g -verify_return_error </dev/null 2>&1)
  # hybrid KEM shows as "Negotiated TLS1.3 group", classic ECDH as "Peer Temp Key"
  grp=$(sed -n -e 's/^Negotiated TLS1.3 group: //p' -e 's/^Peer Temp Key: \([^,]*\),.*/\1/p' <<<"$r" | grep -v NULL | head -1)
  [ "$grp" = "$g" ] && grep -q "Verify return code: 0 (ok)" <<<"$r" && s=ok || { s=FAIL; bad=1; }
  printf '%-4s %-15s %-25s %-15s %s\n' $s $ip $n $g "${grp:-none}"
done; done; done
exit $bad
