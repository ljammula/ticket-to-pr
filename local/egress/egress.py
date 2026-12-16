#!/usr/bin/env python3
"""The box's only way out: an HTTPS CONNECT proxy that allows listed hosts and nothing else.

Runs in its own container, attached to the boxes' internal network (no route out) and to a normal
one. The runner rewrites the allow file between the agent and the gate; it is read on every
connection, so the agent's hosts are gone by the time the gate runs.

Allow file, one entry per line (# comments):
  example.com        that host only
  .example.com       any subdomain of example.com (not example.com itself)
  host:port          a private host (a name or an IP) the box may reach on that port, such as a
                     local model server; only these may be private, and only these may be reached
                     over plain HTTP (http://host:port/... requests are forwarded to it)
Rules (each closes a known bypass of agent sandbox proxies):
  - CONNECT only, port 443 unless the entry names another; plain HTTP is refused
  - the host must be plain lowercase DNS: letters, digits, '-' and '.'; no IP literals, no %, no
    NUL, no non-ASCII (punycode only); a trailing dot is dropped
  - matching is on a label boundary: .github.com never matches evil-github.com
  - an empty file allows nothing
  - the proxy resolves the name itself and dials the address it checked; private, loopback,
    link-local, multicast and reserved addresses are refused unless the entry is host:port
  - through UPSTREAM_PROXY too: a name that resolves here to any such address is refused; one that
    does not resolve here (usual behind a corporate proxy) goes to the upstream by name, logged as
    ip "unresolved-via-upstream": the upstream then decides where it lands; when the upstream
    refuses a listed host, the log says reason "upstream refused" (not the list's refusal) and the
    box gets 502 Upstream Proxy Refused
  - every decision is logged as one JSON line with bytes each way
"""
import asyncio, ipaddress, json, os, re, socket, sys, time

ALLOW_FILE = os.environ.get("ALLOW_FILE", "/egress/allow")
LOG_FILE = os.environ.get("LOG_FILE", "/egress/log.jsonl")
LISTEN = int(os.environ.get("PORT", "3128"))
UPSTREAM = os.environ.get("UPSTREAM_PROXY", "")  # host:port of a corporate proxy to chain through
LABEL = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")


def log(**kw):
    kw["t"] = round(time.time(), 3)
    with open(LOG_FILE, "a") as f:
        f.write(json.dumps(kw) + "\n")


def clean_host(h):
    """The host as plain lowercase DNS, or None."""
    if not h or len(h) > 253 or not h.isascii():
        return None
    h = h.lower()
    if h.endswith("."):
        h = h[:-1]
    labels = h.split(".")
    if len(labels) < 2 or not all(LABEL.match(l) for l in labels):
        return None
    if labels[-1].isdigit():  # 10.0.0.1, 0x7f.1 and friends never reach here as names
        return None
    return h


def load_allow():
    exact, suffixes, private = set(), [], set()
    try:
        lines = open(ALLOW_FILE).read().splitlines()
    except OSError:
        return exact, suffixes, private
    for line in lines:
        e = line.split("#", 1)[0].strip().lower()
        if not e:
            continue
        if ":" in e:
            host, _, port = e.rpartition(":")
            if port.isdigit() and (clean_host(host) or is_ip(host)):
                private.add((host, int(port)))
            continue
        if e.startswith("."):
            if clean_host(e[1:]):
                suffixes.append(e)
        elif clean_host(e):
            exact.add(e)
    return exact, suffixes, private


def allowed(host, port):
    """'public', 'private' (may resolve anywhere), or None."""
    exact, suffixes, private = load_allow()
    if (host, port) in private:
        return "private"
    if port != 443:
        return None
    if host in exact or any(host.endswith(s) for s in suffixes):
        return "public"
    return None


def is_ip(h):
    try:
        ipaddress.ip_address(h)
        return True
    except ValueError:
        return False


def public_ip(ip):
    a = ipaddress.ip_address(ip)
    if isinstance(a, ipaddress.IPv6Address) and a.ipv4_mapped:
        a = a.ipv4_mapped
    return a.is_global and not a.is_multicast


async def resolve(host, port):
    """The addresses host resolves to here; [] when it does not resolve (or DNS does not answer)."""
    try:
        infos = await asyncio.wait_for(
            asyncio.get_running_loop().getaddrinfo(host, port, type=socket.SOCK_STREAM), 10)
    except (OSError, asyncio.TimeoutError):
        return []
    return [i[4][0] for i in infos]


def upstream_ip(ips):
    """A public entry sent through the upstream: what to log as its ip, or None to refuse."""
    if not ips:
        return "unresolved-via-upstream"
    return "upstream" if all(public_ip(i) for i in ips) else None


async def pipe(r, w, counter, key):
    try:
        while True:
            b = await r.read(65536)
            if not b:
                break
            counter[key] += len(b)
            w.write(b)
            await w.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        try:
            w.close()
        except Exception:
            pass


async def forward_http(head, parts, cr, cw):
    """Plain HTTP, only to a host:port entry (a local model server on the LAN)."""
    rest = parts[1][len("http://"):]
    hostport, slash, path = rest.partition("/")
    host, _, port = hostport.rpartition(":")
    if not port:
        host, port = hostport, "80"
    host = host.lower()
    _, _, private = load_allow()
    if not port.isdigit() or (host, int(port)) not in private:
        log(decision="deny", reason="plain HTTP to a host that is not a host:port entry", target=parts[1][:200])
        cw.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
        return
    ur, uw = await asyncio.wait_for(asyncio.open_connection(host, int(port)), 15)
    first = f"{parts[0]} /{path} {parts[2]}".encode("latin-1")
    uw.write(first + head[head.index(b"\r\n"):])
    await uw.drain()
    n = {"up": len(head), "down": 0}
    await asyncio.gather(pipe(cr, uw, n, "up"), pipe(ur, cw, n, "down"))
    log(decision="allow", host=host, port=int(port), ip=host, up=n["up"], down=n["down"], http=True)


async def handle(cr, cw):
    peer = cw.get_extra_info("peername")
    target = "?"
    try:
        head = await asyncio.wait_for(cr.readuntil(b"\r\n\r\n"), 30)
        first = head.split(b"\r\n", 1)[0].decode("latin-1")
        parts = first.split(" ")
        if len(parts) == 3 and parts[0] != "CONNECT" and parts[1].startswith("http://"):
            await forward_http(head, parts, cr, cw)
            return
        if len(parts) != 3 or parts[0] != "CONNECT":
            log(decision="deny", reason="not CONNECT", line=first[:200], peer=str(peer))
            cw.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            return
        target = parts[1]
        host, _, port = target.rpartition(":")
        host = clean_host(host)
        if host is None or not port.isdigit():
            log(decision="deny", reason="bad host", target=target[:200])
            cw.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        port = int(port)
        kind = allowed(host, port)
        if kind is None:
            log(decision="deny", reason="not allowed", host=host, port=port)
            cw.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        ips = await resolve(host, port)
        if UPSTREAM and kind == "public":
            # Checked here first: the upstream would connect a name that resolves to this network.
            ip = upstream_ip(ips)
            if ip is None:
                log(decision="deny", reason="resolves to a private address", host=host, ips=ips, upstream=True)
                cw.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
                return
            uh, _, up = UPSTREAM.rpartition(":")
            ur, uw = await asyncio.wait_for(asyncio.open_connection(uh, int(up)), 15)
            uw.write(f"CONNECT {host}:{port} HTTP/1.1\r\nHost: {host}:{port}\r\n\r\n".encode())
            await uw.drain()
            resp = await asyncio.wait_for(ur.readuntil(b"\r\n\r\n"), 30)
            status = resp.split(b"\r\n", 1)[0].split(b" ")
            code = status[1].decode("latin-1") if len(status) > 1 and re.fullmatch(rb"\d{3}", status[1]) else "?"
            if code != "200":
                # The list allowed it; the dev's own proxy said no: not the lock's refusal, so kept apart.
                log(decision="deny", reason="upstream refused", host=host, port=port, upstream_status=code)
                cw.write(b"HTTP/1.1 502 Upstream Proxy Refused\r\n\r\n")
                return
        else:
            ok = [i for i in ips if kind == "private" or public_ip(i)]
            if not ok:
                log(decision="deny", reason="does not resolve" if not ips else "resolves to a private address",
                    host=host, ips=ips)
                cw.write(b"HTTP/1.1 403 Forbidden\r\n\r\n")
                return
            ip = ok[0]
            ur, uw = await asyncio.wait_for(asyncio.open_connection(ip, port), 15)
        cw.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        await cw.drain()
        n = {"up": 0, "down": 0}
        t0 = time.time()
        await asyncio.gather(pipe(cr, uw, n, "up"), pipe(ur, cw, n, "down"))
        log(decision="allow", host=host, port=port, ip=ip, up=n["up"], down=n["down"],
            secs=round(time.time() - t0, 1))
    except Exception as e:  # every error path denies
        log(decision="deny", reason=f"error: {type(e).__name__}", target=target[:200])
        try:
            cw.write(b"HTTP/1.1 502 Bad Gateway\r\n\r\n")
        except Exception:
            pass
    finally:
        try:
            cw.close()
        except Exception:
            pass


async def main():
    srv = await asyncio.start_server(handle, "0.0.0.0", LISTEN)
    print(f"egress: listening on {LISTEN}, allow file {ALLOW_FILE}", flush=True)
    async with srv:
        await srv.serve_forever()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--check":  # egress.py --check host port: the decision
        h = clean_host(sys.argv[2])
        print(allowed(h, int(sys.argv[3])) if h else None)
        sys.exit(0)
    asyncio.run(main())
