#!/usr/bin/env python3
"""The login relay: puts the agent's sign-in on its model calls, outside the box.

The box holds a placeholder and this relay's address (http://tp-relay:3129). A request that carries
the placeholder, for a listed method and path, goes to one fixed host over TLS with the real
credential in its place; anything else is refused here. Runs in a container of its own on the box's
internal network, for one agent session at a time (local/lib/relay.sh), so no gate or test of the
change ever meets it.

  RELAY_HOST       the model API's host, such as api.anthropic.com (port 443, certificate checked)
  RELAY_ALLOW      what may be asked, one "<METHOD> <path>" a line, matched whole
  RELAY_KEY        the placeholder, made for this session
  RELAY_SECRET     the credential
  RELAY_HEADERS    headers it sets itself, one "<name>: <value>" a line; the box's own of that name is
                   dropped, and with no value none is sent
  UPSTREAM_PROXY   host:port of a corporate proxy to go through
  LOG_FILE         one JSON line per request (host, status, bytes; no header, no body), in the egress log's form

What it does not stop: code in the box can use the placeholder to call the listed paths while the
session runs. It cannot take the credential away, nor use one of its own.
"""
import collections, hmac, http.client, http.server, json, os, re, sys, threading, time

HOST = os.environ.get("RELAY_HOST", "")
ALLOW = {tuple(l.split(" ", 1)) for l in os.environ.get("RELAY_ALLOW", "").splitlines() if " " in l}
KEY = os.environ.get("RELAY_KEY", "")
SECRET = os.environ.get("RELAY_SECRET", "")
HEADERS = [l.partition(": ")[::2] for l in os.environ.get("RELAY_HEADERS", "").splitlines() if l]
UPSTREAM = os.environ.get("UPSTREAM_PROXY", "")
LOG_FILE = os.environ.get("LOG_FILE", "/egress/log.jsonl")
PORT = int(os.environ.get("PORT", "3129"))
IDLE = 900  # seconds without a byte, either way: a long answer pings well within it
STRANGER = 30  # the same, until a connection has shown the placeholder
PER_PEER = 64  # connections at once from one container: a service on the network cannot use up the threads
# Never passed on: the box's credentials, and what belongs to one connection (RFC 9110, 7.6.1).
DROP = {"host", "authorization", "x-api-key", "cookie", "content-length", "connection", "keep-alive", "te",
        "trailer", "transfer-encoding", "upgrade", "expect", "forwarded", "via"} | {n.lower() for n, _ in HEADERS}
DROP_BACK = {"connection", "keep-alive", "transfer-encoding", "content-length", "set-cookie", "trailer", "upgrade"}


def log(**kw):
    kw["t"] = round(time.time(), 3)
    with open(LOG_FILE, "a") as f:
        f.write(json.dumps(kw) + "\n")


def connect():
    """A TLS connection to HOST and nowhere else, through the corporate proxy when there is one."""
    if not UPSTREAM:
        return http.client.HTTPSConnection(HOST, 443, timeout=IDLE)
    uh, _, up = UPSTREAM.rpartition(":")
    c = http.client.HTTPSConnection(uh, int(up), timeout=IDLE)
    c.set_tunnel(HOST, 443, {"Host": f"{HOST}:443"})
    return c


class Relay(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = STRANGER

    def log_message(self, *a):
        pass

    def refuse(self, code, reason, host="tp-relay"):
        log(decision="deny", host=host, reason=reason)
        body = json.dumps({"type": "error", "error": {"type": "permission_error", "message": f"ticket-to-pr login relay: {reason}"}}).encode()
        self.close_connection = True  # the request's body was not read
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def relay(self):
        path, _, query = self.path.partition("?")
        given = self.headers.get_all("Authorization") or []
        if len(given) != 1 or not hmac.compare_digest(given[0].encode("utf-8", "replace"), f"Bearer {KEY}".encode()):
            return self.refuse(401, "not this session's placeholder")
        self.connection.settimeout(IDLE)
        if (self.command, path) not in ALLOW or not re.fullmatch(r"[A-Za-z0-9_.=&-]*", query):
            return self.refuse(403, "not a call it passes on: " + re.sub(r"[^!-~]", "?", f"{self.command}:{path}")[:200])
        # One plain length, so that both ends agree on where a request stops.
        size = self.headers.get_all("Content-Length") or []
        if self.headers.get("Transfer-Encoding") is not None or len(size) != 1 or not re.fullmatch(r"[0-9]{1,12}", size[0]):
            return self.refuse(411, "a call needs one Content-Length")
        size = int(size[0])
        own = {h.strip().lower() for v in self.headers.get_all("Connection") or [] for h in v.split(",")}
        up = connect()
        try:
            up.putrequest(self.command, self.path, skip_host=True, skip_accept_encoding=True)
            up.putheader("Host", HOST)
            up.putheader("Authorization", f"Bearer {SECRET}")
            up.putheader("Content-Length", str(size))
            for k, v in HEADERS:
                if v:
                    up.putheader(k, v)
            for k, v in self.headers.items():
                n = k.lower().replace("_", "-")   # some servers read the two as one
                if not {k.lower(), n} & (DROP | own) and not n.startswith(("proxy-", "x-forwarded-")):
                    up.putheader(k, " ".join(v.split()))
            up.endheaders()
            left = size
            while left:
                b = self.rfile.read1(min(left, 65536))
                if not b:
                    raise ConnectionError("the box stopped sending")
                left -= len(b)
                try:
                    up.send(b)
                except (BrokenPipeError, ConnectionResetError):  # it answered before the end (too large, say)
                    self.close_connection = True
                    break
            self.answer(up.getresponse(), size)
        finally:
            up.close()

    def answer(self, r, sent):
        """The API's answer, passed on as it comes (a streamed one too)."""
        length, back = r.getheader("Content-Length"), 0
        self.send_response_only(r.status, r.reason)
        for k, v in r.getheaders():
            if k.lower() not in DROP_BACK:
                self.send_header(k, v)
        self.send_header(*(("Transfer-Encoding", "chunked") if length is None else ("Content-Length", length)))
        self.end_headers()
        self.started = True
        try:
            while b := r.read1(65536):
                back += len(b)
                self.wfile.write(b if length is not None else b"%x\r\n%s\r\n" % (len(b), b))
                self.wfile.flush()
            if length is None:
                self.wfile.write(b"0\r\n\r\n")
            elif str(back) != length:  # cut short: the box sees the end now, and tries again
                self.close_connection = True
        finally:
            log(decision="allow", host=HOST, port=443, ip="login relay", status=r.status, up=sent, down=back)

    def handle_call(self):
        self.started = False
        try:
            self.relay()
        except Exception as e:  # every error path ends the connection; the message never holds a header
            self.close_connection = True
            if self.started:
                return
            try:
                if UPSTREAM and str(e).startswith("Tunnel connection failed"):
                    self.refuse(502, "upstream refused", HOST)  # the dev's own proxy said no: as egress.py logs it
                else:
                    self.refuse(502, f"error: {type(e).__name__}", HOST)
            except OSError:
                pass

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = handle_call


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 64

    def __init__(self, *a):
        self.peers, self.lock = collections.Counter(), threading.Lock()
        super().__init__(*a)

    def process_request(self, request, client_address):
        with self.lock:
            full = self.peers[client_address[0]] >= PER_PEER
            self.peers[client_address[0]] += not full
        if full:
            return self.shutdown_request(request)
        try:
            super().process_request(request, client_address)
        except BaseException:  # no thread to be had: the caller closes the connection
            self.gone(client_address)
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.gone(client_address)

    def gone(self, client_address):
        with self.lock:
            self.peers[client_address[0]] -= 1


def main():
    if not (HOST and ALLOW and KEY and SECRET):
        sys.exit("relay: RELAY_HOST, RELAY_ALLOW, RELAY_KEY and RELAY_SECRET must be set")
    srv = Server(("0.0.0.0", PORT), Relay)
    print(f"relay: listening on {PORT} for {HOST}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
