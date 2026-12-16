#!/usr/bin/env python3
"""Offline tests of the box's egress proxy rules (local/egress/egress.py): python3 tests/egress.py"""
import os, sys, tempfile, importlib.util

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
os.remove(f"{d}/allow")
check("missing file allows nothing", decide("api.anthropic.com"), None)
print(f"{fails} failed"); sys.exit(1 if fails else 0)
