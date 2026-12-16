#!/usr/bin/env python3
"""Offline tests of the box's egress proxy rules (local/egress/egress.py): python3 tests/egress.py"""
import asyncio, json, os, sys, tempfile, importlib.util

d = tempfile.mkdtemp()
os.environ["ALLOW_FILE"] = f"{d}/allow"
os.environ["LOG_FILE"] = f"{d}/log"
spec = importlib.util.spec_from_file_location("egress", os.path.join(os.path.dirname(__file__), "..", "local", "egress", "egress.py"))
e = importlib.util.module_from_spec(spec); spec.loader.exec_module(e)

fails = 0
def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n  want {want!r} got {got!r}"))

def decide(host, port=443):
    h = e.clean_host(host)
    return e.allowed(h, port) if h else None

open(f"{d}/allow", "w").write("")
check("empty list allows nothing", decide("api.anthropic.com"), None)

open(f"{d}/allow", "w").write("api.anthropic.com\n.pythonhosted.org # comment\nproxy.golang.org\nmodels.lan:8080\n")
check("exact host", decide("api.anthropic.com"), "public")
check("case and trailing dot", decide("API.Anthropic.COM."), "public")
check("exact entry does not cover subdomains", decide("x.api.anthropic.com"), None)
check("suffix entry covers subdomains", decide("files.pythonhosted.org"), "public")
check("suffix entry is not the bare domain", decide("pythonhosted.org"), None)
check("label boundary: evil-prefix", decide("evilpythonhosted.org"), None)
check("label boundary: lookalike", decide("proxy.golang.org.evil.com"), None)
check("NUL byte", decide("evil.com\x00.proxy.golang.org"), None)
check("percent-encoded", decide("evil.com%00.proxy.golang.org"), None)
check("IP literal v4", decide("1.2.3.4"), None)
check("IP literal hex", decide("0x7f.0x0.0x0.0x1"), None)
check("IP literal v6", decide("[::1]"), None)
check("non-ASCII", decide("prоxy.golang.org"), None)  # Cyrillic o
check("port other than 443", decide("proxy.golang.org", 80), None)
check("private entry needs its port", decide("models.lan", 8080), "private")
check("private entry other port", decide("models.lan", 443), None)
check("underscore", decide("a_b.golang.org"), None)
check("public_ip: private", e.public_ip("10.0.0.5"), False)
check("public_ip: metadata", e.public_ip("169.254.169.254"), False)
check("public_ip: loopback v6", e.public_ip("::1"), False)
check("public_ip: mapped private", e.public_ip("::ffff:192.168.1.1"), False)
check("public_ip: public", e.public_ip("8.8.8.8"), True)
open(f"{d}/allow", "a").write("192.168.1.79:8080\n")
check("private IP entry", decide("192.168.1.79", 8080), None)  # names only through CONNECT
check("private IP entry is loaded", ("192.168.1.79", 8080) in e.load_allow()[2], True)

# Through a corporate proxy (UPSTREAM_PROXY): the name is still checked here first.
check("upstream_ip: unresolved here", e.upstream_ip([]), "unresolved-via-upstream")
check("upstream_ip: public", e.upstream_ip(["93.184.216.34"]), "upstream")
check("upstream_ip: any private refuses", e.upstream_ip(["93.184.216.34", "10.0.0.5"]), None)
check("upstream_ip: metadata", e.upstream_ip(["169.254.169.254"]), None)
check("upstream_ip: loopback v6", e.upstream_ip(["::1"]), None)

async def via_upstream(ips):
    """CONNECT internal.example.com:443 through egress.py chained to a fake upstream, with the name
    resolving here to ips: (the status line the box gets, CONNECT lines the upstream saw, last log line)."""
    seen = []
    async def upstream(r, w):
        seen.append((await r.readuntil(b"\r\n\r\n")).split(b"\r\n", 1)[0].decode())
        w.write(b"HTTP/1.1 200 OK\r\n\r\n"); await w.drain(); w.close()
    up = await asyncio.start_server(upstream, "127.0.0.1", 0)
    px = await asyncio.start_server(e.handle, "127.0.0.1", 0)
    async def fake_resolve(host, port):
        return ips
    e.resolve, e.UPSTREAM = fake_resolve, "127.0.0.1:%d" % up.sockets[0].getsockname()[1]
    r, w = await asyncio.open_connection("127.0.0.1", px.sockets[0].getsockname()[1])
    w.write(b"CONNECT internal.example.com:443 HTTP/1.1\r\n\r\n"); await w.drain()
    status = (await r.readuntil(b"\r\n")).decode().strip()
    w.close(); await asyncio.sleep(0.1)
    up.close(); px.close()
    return status, seen, json.loads(open(os.environ["LOG_FILE"]).read().splitlines()[-1])

open(f"{d}/allow", "w").write("internal.example.com\n")
st, seen, last = asyncio.run(via_upstream(["10.1.2.3"]))
check("upstream: a name resolving to a private address is refused", (st.split()[1], seen, last["reason"]),
      ("403", [], "resolves to a private address"))
st, seen, last = asyncio.run(via_upstream([]))
check("upstream: an unresolved name goes to the upstream", (st.split()[1], seen), ("200", ["CONNECT internal.example.com:443 HTTP/1.1"]))
check("upstream: and is logged unresolved-via-upstream", (last["decision"], last["ip"]), ("allow", "unresolved-via-upstream"))
st, seen, last = asyncio.run(via_upstream(["93.184.216.34"]))
check("upstream: a public name goes to the upstream", (st.split()[1], last["ip"]), ("200", "upstream"))

os.remove(f"{d}/allow")
check("missing file allows nothing", decide("api.anthropic.com"), None)
print(f"{fails} failed"); sys.exit(1 if fails else 0)
