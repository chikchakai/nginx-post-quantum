"""Post-quantum TLS as a real browser sees it: Chromium opens each URL and prints the TLS key exchange group of every
https host the page talked to (CDP securityDetails). Exit code 1 if the URL's own host did not use ML-KEM;
other hosts (CDNs, analytics) are listed for information.
Needs: pip install playwright && playwright install chromium
Run:   python check_browser_pq.py https://example.com [more urls]"""
import sys
from urllib.parse import urlsplit
from playwright.sync_api import sync_playwright

urls = sys.argv[1:] or sys.exit(__doc__)
bad = False
with sync_playwright() as pw:
    br = pw.chromium.launch()
    for url in urls:
        ctx = br.new_context(); page = ctx.new_page()
        groups = {}
        cdp = ctx.new_cdp_session(page); cdp.send('Network.enable')
        def got(e, groups=groups):
            sd = e['response'].get('securityDetails')
            if sd: groups.setdefault(urlsplit(e['response']['url']).hostname, set()).add(f"{sd['protocol']} {sd.get('keyExchangeGroup') or sd.get('keyExchange')}")
        cdp.on('Network.responseReceived', got)
        try:
            page.goto(url, wait_until='load', timeout=60000); page.wait_for_timeout(2000)
        except Exception as e:
            print(f'{url}: FAIL {str(e).splitlines()[0][:150]}')
        own = urlsplit(page.url).hostname   # after redirects
        ok = any('MLKEM' in g for g in groups.get(own, ()))
        bad |= not ok
        print(f"{url}: {'ok' if ok else 'NOT post-quantum'}")
        for h, g in sorted(groups.items()):
            print(f"    {'*' if h == own else ' '} {h}: {', '.join(sorted(g))}")
        ctx.close()
    br.close()
sys.exit(bad)
