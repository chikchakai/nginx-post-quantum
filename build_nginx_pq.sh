#!/bin/bash
# Build Ubuntu's own nginx (same version, same Ubuntu security patches, same configure arguments as the installed
# package) with OpenSSL 3.5 LTS linked in statically, so TLS 1.3 can use X25519MLKEM768 (post-quantum).
# Installs nothing: result in /root/pq-nginx/out. Install with install_nginx_pq.sh.
# Rerun after every Ubuntu nginx security update (apt keeps nginx on hold, see install_nginx_pq.sh).
# Usage (root, Ubuntu 24.04): build_nginx_pq.sh [openssl_version] [ubuntu_nginx_version]
#   Ubuntu security update (nginx is held): apt-cache policy nginx -> Candidate, then build_nginx_pq.sh 3.5.10 <Candidate>
set -euo pipefail
for c in gcc make curl gpg dpkg-source; do command -v $c >/dev/null || { echo "missing $c: apt-get install -y build-essential dpkg-dev libpcre2-dev zlib1g-dev curl gnupg"; exit 1; }; done
OSSL=${1:-3.5.10}
OSSL_KEY=B146647E45A7B33947AB226B2A2C87D161692D40   # OpenSSL release certificate (primary key), openssl-library.org/source
W=/root/pq-nginx
NGV=${2:-$(dpkg-query -W -f='${Version}' nginx)}    # the installed Ubuntu package version
UPV=${NGV%%-*}
mkdir -p $W/out && cd $W

# Configure arguments of the Ubuntu binary; saved once, because after install `nginx -V` shows ours.
if [ ! -s configure-args ]; then
  grep -q "built with OpenSSL 3.0" <<<"$(/usr/sbin/nginx -V 2>&1)" || { echo "installed nginx is not Ubuntu's; restore backup first"; exit 1; }
  /usr/sbin/nginx -V 2>&1 | sed -n 's/^configure arguments: //p' \
    | sed -E 's/ --with-(http_geoip|http_image_filter|http_perl|http_xslt|stream_geoip)_module=dynamic//g; s/ --with-mail=dynamic//; s/ --with-mail_ssl_module//' \
    > configure-args   # dropped: dynamic modules this build does not carry (install refuses if one of them is enabled)
fi

# Ubuntu source of exactly the installed version; apt checks it against the signed archive (Release -> Sources -> .dsc).
if [ ! -d nginx-src-$NGV ]; then
  S=/etc/apt/sources.list.d/pq-src.sources   # hosting mirrors often carry no sources: Ubuntu's own archive
  trap 'rm -f $S' EXIT
  printf '%s\n' "Types: deb-src" "URIs: http://archive.ubuntu.com/ubuntu" "Suites: noble noble-updates" "Components: main" \
    "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg" "" "Types: deb-src" "URIs: http://security.ubuntu.com/ubuntu" \
    "Suites: noble-security" "Components: main" "Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg" > $S
  apt-get update -qq
  rm -rf nginx-$UPV && apt-get source -qq "nginx=$NGV" || true
  rm -f $S && apt-get update -qq
  [ -d nginx-$UPV ] || { echo "apt-get source failed"; exit 1; }
  mv nginx-$UPV nginx-src-$NGV
fi

# OpenSSL release tarball, PGP signature checked against the pinned release key.
T=openssl-$OSSL.tar.gz
if [ ! -d openssl-$OSSL ]; then
  U=https://github.com/openssl/openssl/releases/download/openssl-$OSSL
  curl -fsSLO $U/$T && curl -fsSLO $U/$T.asc
  export GNUPGHOME=$W/gnupg && mkdir -p -m700 $GNUPGHOME
  curl -fsSL https://openssl-library.org/source/pubkeys.asc | gpg -q --import
  # VALIDSIG's last field is the primary key of the signing subkey. Here-strings, not pipes: under pipefail `cmd | grep -q` fails when grep exits first
  grep -q "VALIDSIG .* $OSSL_KEY$" <<<"$(gpg --status-fd 1 --verify $T.asc $T 2>/dev/null)" || { echo "bad OpenSSL signature"; exit 1; }
  gpgconf --kill all   # no gpg-agent/dirmngr left running on the server
  tar xzf $T
fi

cd nginx-src-$NGV
[ -f objs/Makefile ] && make clean >/dev/null
eval "./configure $(cat ../configure-args) --with-openssl=$W/openssl-$OSSL --with-openssl-opt='--openssldir=/usr/lib/ssl no-docs no-tests'" > ../configure.log
nice -n 19 make -j2 > ../make.log 2>&1 || { tail -40 ../make.log; exit 1; }
strip -o $W/out/nginx objs/nginx
strip --strip-unneeded -o $W/out/ngx_stream_module.so objs/ngx_stream_module.so
cp $W/openssl-$OSSL/.openssl/bin/openssl $W/out/openssl   # 3.5 client for checks; system openssl stays 3.0
cd $W/out && sha256sum nginx ngx_stream_module.so openssl > SHA256SUMS
./nginx -V 2>&1 | sed -n '1p;3p'
