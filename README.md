# nginx-post-quantum

[![test](https://github.com/chikchakai/nginx-post-quantum/actions/workflows/test.yml/badge.svg)](https://github.com/chikchakai/nginx-post-quantum/actions/workflows/test.yml)

Post-quantum TLS key exchange (**X25519MLKEM768**) for the stock nginx of **Ubuntu 24.04**, switched on without downtime, with a one-command rollback.

Ubuntu 24.04 ships nginx linked against OpenSSL 3.0, which has no ML-KEM. These scripts rebuild *Ubuntu's own nginx package source* (same version, same security patches, same configure arguments) with OpenSSL 3.5 LTS linked in statically, swap the running binary with nginx's zero-downtime upgrade (`USR2`), and add one line to `nginx.conf`:

```nginx
ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;
```

Clients that offer the hybrid (current Chrome, Edge, Firefox, Safari) get it. Older clients keep connecting with X25519 or P-256, exactly as before. The system OpenSSL is not touched.

We wrote this for [ChikChak](https://chikchak.ai), a till and ordering platform for cafés and restaurants, and run it in production.

## What it protects, and what it does not

- **Protects** against "harvest now, decrypt later": traffic recorded today cannot be decrypted by a future quantum computer, because the session key depends on ML-KEM-768 (NIST FIPS 203) as well as X25519.
- **Does not** make your certificates post-quantum. Public certificate authorities do not issue post-quantum certificates yet, so server authentication stays classical (RSA or ECDSA). Don't call the result "quantum-safe" without that caveat.

## Requirements

- Ubuntu 24.04 (noble), root.
- nginx installed from Ubuntu's own packages (`apt install nginx`) and running under systemd. With nginx from nginx.org or a PPA the build normally stops, because Ubuntu's archive has no source for that version, but that case is not tested: don't try it.
- Dynamic modules: none, or `libnginx-mod-stream`. With any other module enabled in `/etc/nginx/modules-enabled` the install stops before changing anything, because that module is not rebuilt.
- `nginx.conf` with the usual top-level `http {` block and no `ssl_ecdh_curve` of your own in it (a duplicate fails the config test, and the install stops before changing anything).
- Build tools:

```sh
apt-get install -y git build-essential dpkg-dev libpcre2-dev zlib1g-dev curl gnupg
```

## Install

```sh
git clone https://github.com/chikchakai/nginx-post-quantum.git
cd nginx-post-quantum
./build_nginx_pq.sh      # 10-20 minutes, installs nothing, result in /root/pq-nginx/out
./install_nginx_pq.sh    # swaps the binary without downtime, turns the hybrid on
./check_pq.sh your.domain
```

`build_nginx_pq.sh`

- takes the source of exactly the installed nginx version from Ubuntu's archive (apt verifies it against the signed archive);
- downloads the OpenSSL release tarball and verifies its PGP signature against the pinned OpenSSL release key;
- builds with the configure arguments of your installed binary, at low priority, so it can run on a live server;
- writes `nginx`, `ngx_stream_module.so`, an `openssl` 3.5 client for checks and `SHA256SUMS` to `/root/pq-nginx/out`.

`build_nginx_pq.sh <openssl_version> <ubuntu_nginx_version>` builds other versions; the default OpenSSL is pinned in the script, pass a newer 3.5.x when one is released.

`install_nginx_pq.sh`

- backs up the Ubuntu binary, the stream module and `nginx.conf` to `/root/pq-nginx/backup`;
- tests the new binary against your real configuration plus the new line *before* touching anything live;
- replaces the files, starts a new master with `USR2`, lets the old workers finish (60 s), then makes systemd follow the new master;
- puts `nginx`, `nginx-common` (and `libnginx-mod-stream`) on `apt-mark hold`, otherwise the next `apt upgrade` would bring back a binary that fails on the new line.

To use one build on several identical servers, copy `/root/pq-nginx/out` to each and run `install_nginx_pq.sh` there.

## Roll back

```sh
./install_nginx_pq.sh rollback
```

Puts the Ubuntu binary and module back, removes every `nginx.conf` line that contains `X25519MLKEM768` (the one the install added; your other edits stay), switches masters the same zero-downtime way and removes the hold.

## Security updates: read this

While the packages are on hold, **Ubuntu's nginx security updates do not install themselves**. When `apt-cache policy nginx` shows a newer Candidate, rebuild and reinstall:

```sh
./build_nginx_pq.sh <openssl 3.5.x> <Candidate>
./install_nginx_pq.sh
```

The same goes for OpenSSL 3.5 security releases: OpenSSL is linked into the binary, so a fix arrives only with a rebuild.

## Check any site

None of this needs our build. Any OpenSSL 3.5+ client works, against any server:

```sh
openssl s_client -connect example.com:443 -servername example.com -groups X25519MLKEM768 </dev/null 2>/dev/null | grep "Negotiated TLS1.3 group"
```

`check_pq.sh` does that for a list of names and also checks that an old client (X25519 only) still gets in. On the server it uses the client that the build left in `/root/pq-nginx/out`; elsewhere it needs `openssl` 3.5+ in `PATH`, or `OPENSSL=/path/to/openssl`:

```sh
./check_pq.sh example.com www.example.com
IPS="192.0.2.10 192.0.2.11" ./check_pq.sh example.com    # every name through every entry point, before DNS points there
```

`check_browser_pq.py` shows what a real browser negotiates, for the page and every host it loads from:

```sh
pip install playwright && playwright install chromium
python check_browser_pq.py https://example.com
```

Or by hand in Chrome: F12 → Security → the "Connection" line.

## What is tested, and what is not

Every push runs [`test/run.sh`](test/run.sh) on GitHub Actions in two environments: a GitHub-hosted Ubuntu 24.04 virtual machine with the stream module, and a minimal `ubuntu:24.04` image booted with systemd. The test builds, installs, checks, rolls back and installs again. From the first install to the end one client keeps opening new HTTPS connections, one after another; a single failed request fails the test.

Not tested, so treat as unknown:

- Anything other than Ubuntu 24.04 on x86-64: other Ubuntu releases, Debian, arm64.
- nginx from nginx.org, PPAs or other distributions.
- Rollback on a production server. We run the install path in production; rollback has only been exercised by the test above.
- Long-lived connections during the swap. By design, a connection still open on the old workers 60 seconds after the swap (a websocket, for example) is closed and the client has to reconnect.
- Performance under heavy load. The hybrid adds about 1.2 KB to the client's first handshake message and 1.1 KB to the server's.

## License

MIT
