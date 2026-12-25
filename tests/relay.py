#!/usr/bin/env python3
"""Offline tests of the login relay (local/egress/relay.py, local/lib/relay.sh): python3 tests/relay.py"""
import base64, http.client, http.server, importlib.util, json, os, socket, subprocess, tempfile, threading, time

d = tempfile.mkdtemp()
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
KEY, SECRET = "tp-placeholder-abc", "real-credential-0123456789"
os.environ.update(RELAY_HOST="api.example.com", RELAY_KEY=KEY, RELAY_SECRET=SECRET, LOG_FILE=f"{d}/log", UPSTREAM_PROXY="",
                  RELAY_ALLOW="POST /v1/messages\nPOST /v1/messages/count_tokens", RELAY_HEADERS="The-Account: acct-1\nthe-none: \n")
spec = importlib.util.spec_from_file_location("relay", f"{ROOT}/local/egress/relay.py")
r = importlib.util.module_from_spec(spec); spec.loader.exec_module(r)

fails = 0
def check(name, got, want):
    global fails
    fails += got != want
    print(("ok   " if got == want else "FAIL ") + name + ("" if got == want else f"\n  want {want!r}\n  got  {got!r}"))

seen, gate = [], threading.Event()
class Api(http.server.BaseHTTPRequestHandler):
    """The model API's part: records what reached it, answers by what the body asks."""
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        seen.append((self.path, {k.lower(): v for k, v in self.headers.items()}, body))
        if body == b"stream":
            self.send_response(200); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
            self.wfile.write(b"5\r\nfirst\r\n"); self.wfile.flush()
            gate.wait(10); self.wfile.write(b"4\r\nlast\r\n0\r\n\r\n"); return
        if body == b"cut":
            self.send_response(200); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
            self.wfile.write(b"5\r\nfirst\r\n"); self.close_connection = True; return
        if body == b"short":
            self.send_response(200); self.send_header("Content-Length", "50"); self.end_headers()
            self.wfile.write(b"7 bytes"); self.close_connection = True; return
        self.send_response(302 if body == b"redirect" else 429 if body == b"busy" else 200)
        self.send_header("Location", "https://evil.example.com/"); self.send_header("Set-Cookie", "a=b"); self.send_header("Retry-After", "7")
        self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"ok")

def serve(handler):
    s = (r.Server if handler is r.Relay else http.server.ThreadingHTTPServer)(("127.0.0.1", 0), handler); s.daemon_threads = True
    threading.Thread(target=s.serve_forever, daemon=True).start()
    if handler is r.Relay: globals()["srv_relay"] = s
    return s.server_address[1]
api, relay = serve(Api), serve(r.Relay)
real_connect = r.connect
r.connect = lambda: http.client.HTTPConnection("127.0.0.1", api, timeout=10)

def ask(method="POST", path="/v1/messages", body=b"{}", key=KEY, **headers):
    c = http.client.HTTPConnection("127.0.0.1", relay, timeout=10)
    c.request(method, path, body, {**({"Authorization": f"Bearer {key}"} if key else {}), **{k.replace("_", "-"): v for k, v in headers.items()}})
    a = c.getresponse(); return a.status, a.read(), a
def raw(text):
    """The status of a request sent as written: what http.client would refuse to send."""
    s = socket.create_connection(("127.0.0.1", relay), 10); s.sendall(text.encode("latin-1"))
    out = s.recv(65536).decode("latin-1"); s.close()
    return int(out.split(" ")[1])

st, body, a = ask(path="/v1/messages?beta=true", x_api_key="own", Cookie="c", Proxy_Authorization="p", X_Forwarded_For="f", X_Hop="h", Connection="x-hop", anthropic_beta="b1")
path, got, sent = seen.pop()
check("a listed call goes through, its query and body kept", (st, body, path, sent), (200, b"ok", "/v1/messages?beta=true", b"{}"))
check("it carries the credential, for the API's host", (got["authorization"], got["host"]), (f"Bearer {SECRET}", "api.example.com"))
check("the placeholder and the box's own credentials do not go on",
      sorted(k for k, v in got.items() if KEY in v or k in ("x-api-key", "cookie", "proxy-authorization", "x-hop")), [])
check("the agent's other headers do", got["anthropic-beta"], "b1")
check("a header the relay sets is there, one with no value is not", (got.get("the-account"), "the-none" in got), ("acct-1", False))
for name in ("the-account", "THE-ACCOUNT", "The_Account", "the-none", "proxy_authorization", "X_Forwarded_For"):
    ask(**{name.replace("-", "_") if "_" not in name else name: "other"}); raw(f"POST /v1/messages HTTP/1.1\r\nAuthorization: Bearer {KEY}\r\n{name}: other\r\nContent-Length: 0\r\n\r\n")
    check(f"the box's own {name} is dropped", ["other" in x[1].values() for x in seen], [False, False]); seen.clear()
check("the API's cookies do not come back", a.getheader("Set-Cookie"), None)
check("an API error comes back as it is", (lambda x: (x[0], x[2].getheader("Retry-After")))(ask(body=b"busy")), (429, "7"))
check("a redirect is passed on, never followed", (ask(body=b"redirect")[0], len(seen)), (302, 2))
seen.clear()

for name, kw in [("no placeholder", {"key": ""}), ("another placeholder", {"key": "tp-placeholder-abd"}), ("the credential itself", {"key": SECRET}),
                 ("a key of its own", {"key": "", "x_api_key": "attacker"})]:
    check(f"refused, 401: {name}", ask(**kw)[0], 401)
for m, p in [("GET", "/v1/messages"), ("POST", "/"), ("POST", "/v1/files"), ("POST", "/v1/messages/batches"), ("POST", "/v1/messages/"),
             ("POST", "/v1/../v1/messages"), ("POST", "/v1/%6dessages"), ("POST", "/v1/messages;x"), ("POST", "/V1/messages"),
             ("POST", "https://evil.example.com/v1/messages"), ("POST", "/v1/messages?u=http://x/"), ("PUT", "/v1/messages"), ("DELETE", "/v1/messages")]:
    check(f"refused, 403: {m} {p}", ask(m, p)[0], 403)
line = f"POST /v1/messages HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {KEY}\r\n"
check("refused: two placeholders", raw(line + "Authorization: Bearer x\r\nContent-Length: 0\r\n\r\n"), 401)
check("refused: a chunked call", raw(line + "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n"), 411)
check("refused: a length and chunks", raw(line + "Content-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"), 411)
check("refused: two lengths", raw(line + "Content-Length: 0\r\nContent-Length: 5\r\n\r\n"), 411)
check("refused: a signed length", raw(line + "Content-Length: +5\r\n\r\nhello"), 411)
check("refused: no length", raw(line + "\r\n"), 411)
check("refused: CONNECT", raw("CONNECT evil.example.com:443 HTTP/1.1\r\n\r\n") >= 400, True)
check("none of those reached the API", seen, [])

c = http.client.HTTPConnection("127.0.0.1", relay, timeout=5)
c.request("POST", "/v1/messages", b"stream", {"Authorization": f"Bearer {KEY}"}); a = c.getresponse()
first = a.read1(100); gate.set()   # the API sends the rest only now
check("a streamed answer comes as it is sent", (first, a.read()), (b"first", b"last"))
c.request("POST", "/v1/messages", b"{}", {"Authorization": f"Bearer {KEY}"})
check("the connection takes the next call", c.getresponse().read(), b"ok"); c.close()
try: cut = ask(body=b"cut")[1]
except http.client.IncompleteRead: cut = "incomplete"
check("an answer cut short is not made to look whole", cut, "incomplete")
t0 = time.time()
try: cut = ask(body=b"short")[1]
except http.client.IncompleteRead: cut = "incomplete"
check("nor one with a length, and the box is told at once", (cut, time.time() - t0 < 5), ("incomplete", True))
# Connections that never show the placeholder: few at once from one place, and not for long.
idle = [socket.create_connection(("127.0.0.1", relay), 10) for _ in range(r.PER_PEER + 5)]
time.sleep(0.5); idle[-1].settimeout(5)
check("one container's idle connections stop at the cap", idle[-1].recv(1), b"")
for s in idle: s.close()
for _ in range(50):
    time.sleep(0.1)
    if not sum(srv_relay.peers.values()): break
check("and are let go", (sum(srv_relay.peers.values()), ask()[0]), (0, 200))
check("a stranger's connection ends sooner than the agent's", (r.Relay.timeout, r.Relay.timeout < r.IDLE), (30, True))
r.Relay.timeout = 1
c = http.client.HTTPConnection("127.0.0.1", relay, timeout=5); c.auto_open = 0; c.connect(); again = []
for wait in (1.5, 0):   # the agent thinks for longer than a stranger may
    c.request("POST", "/v1/messages", b"{}", {"Authorization": f"Bearer {KEY}"}); again.append(c.getresponse().read()); time.sleep(wait)
c.close(); r.Relay.timeout = r.STRANGER
check("the agent's connection stays open between its calls", again, [b"ok", b"ok"])
start, threading.Thread.start = threading.Thread.start, lambda self: (_ for _ in ()).throw(RuntimeError("can't start new thread"))
srv_relay.handle_error = lambda *a: None
time.sleep(0.2); before = sum(srv_relay.peers.values())
socket.create_connection(("127.0.0.1", relay), 5).recv(1)
threading.Thread.start = start
check("a connection that got no thread is not counted for ever", (sum(srv_relay.peers.values()) - before, ask()[0]), (0, 200))
free = socket.socket(); free.bind(("127.0.0.1", 0)); port = free.getsockname()[1]; free.close()
main = subprocess.Popen(["python3", f"{ROOT}/local/egress/relay.py"], stdout=subprocess.PIPE, env={**os.environ, "PORT": str(port)}); main.stdout.readline()
idle = [socket.create_connection(("127.0.0.1", port), 5) for _ in range(r.PER_PEER + 1)]
check("run as the runner runs it, the cap holds", idle[-1].recv(1), b"")
main.kill(); main.wait(); [s.close() for s in idle]

r.connect = lambda: http.client.HTTPConnection("127.0.0.1", 1, timeout=5)
check("the API out of reach: 502", ask()[0], 502)
def refused():
    raise OSError("Tunnel connection failed: 403 Forbidden")
r.connect, r.UPSTREAM = refused, "proxy.corp:3128"
check("the dev's own proxy says no: 502", ask()[0], 502)
text = open(f"{d}/log").read(); lines = [json.loads(l) for l in text.splitlines()]
check("  logged as the upstream's refusal, for the API's host", (lines[-1]["host"], lines[-1]["reason"]), ("api.example.com", "upstream refused"))
check("the log names the API reached and the relay's refusals", ({l["host"] for l in lines if l["decision"] == "allow"}, any(l["host"] == "tp-relay" and "GET:/v1/messages" in l["reason"] for l in lines)),
      ({"api.example.com"}, True))
check("the log holds no credential and no placeholder", SECRET in text or KEY in text, False)
c = real_connect()
check("through a corporate proxy: a tunnel to the API's host", (c.host, c.port, c._tunnel_host, c._tunnel_port, c._tunnel_headers["Host"], c._context.verify_mode.name),
      ("proxy.corp", 3128, "api.example.com", 443, "api.example.com:443", "CERT_REQUIRED"))
r.UPSTREAM = ""; c = real_connect()
check("the API's certificate is checked", (c.host, c.port, c._context.check_hostname, c._context.verify_mode.name), ("api.example.com", 443, True, "CERT_REQUIRED"))

# The shell side: what the box gets, what docker is told, and where the credential is not.
def sh(script, **env):
    pre = f'''set -u; . local/lib/box.sh; . local/lib/egress.sh; . local/lib/relay.sh; . local/lib/doctor.sh; GATE_TIMEOUT=60 AGENT_TIMEOUT=3600
      docker() {{ printf '%s\\n' "docker $*" >> "{d}/docker"; [ "$1" != run ] || printf '%s' "$RELAY_SECRET" > "{d}/given"; [ "$1" != run ] || printf '%s' "$RELAY_HEADERS" > "{d}/headers"; [ "$1" != logs ] || echo "${{LOGS-relay: listening}}"; }}
      mkdir -p "{d}/home"; use() {{ . "local/agents/$1.sh"; agent_prepare "{d}/home" "{d}" && relay_take; }}; '''
    open(f"{d}/docker", "w").close(); open(f"{d}/given", "w").close()
    p = subprocess.run(["bash", "-c", pre + script], cwd=ROOT, capture_output=True, text=True,
                       env={"PATH": os.environ["PATH"], "HOME": d, "TP_HOME": d, "CLAUDE_CODE_OAUTH_TOKEN": SECRET, **env})
    return p.returncode, p.stdout + p.stderr, open(f"{d}/docker").read()

show = 'relay_up "%s" S net; echo "st=$?"; printf "%%s\\n" "env ${AGENT_ENV[*]-}" "hosts ${AGENT_HOSTS[*]-}" "box ${RELAY_ENV[*]-}"' % d
st, out, did = sh("use claude; " + show)
check("claude: the token is not among what the box gets, by name or value", ("CLAUDE_CODE_OAUTH_TOKEN" in out.split("\nbox ")[0], SECRET in out), (False, False))
check("claude: the box gets a placeholder and the relay's address", ("CLAUDE_CODE_OAUTH_TOKEN=tp-placeholder-" in out, "ANTHROPIC_BASE_URL=http://tp-relay:3129" in out), (True, True))
check("claude: the box may reach no model host itself", "\nhosts \n" in out, True)
check("claude: the rest of its settings stay", "BASH_DEFAULT_TIMEOUT_MS=60000" in out, True)
check("the relay gets the credential, on no command line", (open(f"{d}/given").read(), SECRET in did, "-e RELAY_SECRET -e RELAY_HEADERS -e" in did), (SECRET, False, True))
run = " ".join(did.split("docker run ")[1].split("docker network")[0].split())
check("the relay's container: its host, calls and placeholder, no privileges, an end of its own",
      [w for w in ("--rm --name tp-relay-S --network bridge", "--cap-drop ALL", "--security-opt no-new-privileges", "--memory 256m", "-e RELAY_HOST=api.anthropic.com ",
                   "-e RELAY_ALLOW=POST /v1/messages POST /v1/messages/count_tokens ", "-e RELAY_KEY=" + out.split("CLAUDE_CODE_OAUTH_TOKEN=")[1].split()[0] + " ",
                   "-e UPSTREAM_PROXY= ", "timeout 72h python3 /opt/relay.py") if w not in run], [])
check("it goes through the corporate proxy", "-e UPSTREAM_PROXY=proxy.corp:3128 " in " ".join(sh("use claude; " + show, TP_UPSTREAM_PROXY="proxy.corp:3128")[2].split()), True)
check("the boxes reach it past the egress proxy", sh('egress_env; printf "%s\n" "${EGRESS_ENV[@]}" | grep -ci "^no_proxy=.*,tp-relay"')[1].strip(), "2")
check("the relay joins the box's network once it runs", "docker network connect --alias tp-relay net tp-relay-S" in did, True)
keys = {sh("use claude; " + show)[1].split("tp-placeholder-")[1].split()[0] for _ in range(2)}
check("a new placeholder each session", (len(keys), {len(k) for k in keys}), (2, {32}))
cmd = 'use claude; agent_command hi; printf "%s\n" "${AGENT_CMD[@]}" | grep -c skipWebFetchPreflight'
check("claude: WebFetch leaves the hosts to the network lock, with the relay only", (sh(cmd)[1].strip(), sh(cmd, TP_LOGIN_RELAY="off")[1].strip()), ("1", "0"))
os.makedirs(f"{d}/rev", exist_ok=True); [open(f"{d}/rev/review.{x}", "w").write("0") for x in ("json", "status")]
sh(f'. local/lib/review.sh; review_agent_load() {{ false; }}; rm_tree() {{ :; }}; review_box "{d}/rev" t p')
check("a review that could not start leaves no earlier one to read", os.listdir(f"{d}/rev"), [])
for name, env in [("TP_LOGIN_RELAY=off", {"TP_LOGIN_RELAY": "off"}), ("TP_EGRESS=off", {"TP_EGRESS": "off"})]:
    st, out, did = sh("use claude; " + show, **env)
    check(f"{name}: the sign-in goes in the box as before, no relay starts",
          ("env CLAUDE_CODE_OAUTH_TOKEN" in out, "api.anthropic.com" in out, "\nbox \n" in out, did), (True, True, True, ""))

# Codex: a ChatGPT sign-in, then an API key. The box's home stays empty and its settings name the relay.
os.makedirs(f"{d}/.codex", exist_ok=True)
def jwt(ttl):
    part = lambda o: base64.urlsafe_b64encode(json.dumps(o).encode()).decode().rstrip("=")
    return f"{part({'alg': 'x'})}.{part({'exp': int(time.time()) + ttl, 'n': 'ÿþ?>~'})}.c2ln"
def signin(access=None, key=None, **more):
    tokens = access and {"id_token": "id-token-0123456789", "access_token": access, "refresh_token": "refresh-token-0123456789", "account_id": "acct-me"}
    json.dump({"OPENAI_API_KEY": key, "tokens": tokens, **more}, open(f"{d}/.codex/auth.json", "w"))
codex = "use codex; TP_MODEL=m; agent_command hi; " + show + '; echo "cmd ${AGENT_CMD[*]}"; ls -A "%s/home" "%s/.auth.orig"' % (d, d)
access = jwt(864000); signin(access, auth_mode="chatgpt")
subprocess.run(["rm", "-rf", f"{d}/home"])
st, out, did = sh(codex)
check("codex: nothing of the sign-in is in the box or on a command line, the account neither",
      [w for w in (access, "id-token", "refresh-token", "acct-me") if w in out + did] + os.listdir(f"{d}/home"), [])
check("codex: the relay gets the access token and the account", (open(f"{d}/given").read(), open(f"{d}/headers").read()), (access, "chatgpt-account-id: acct-me\n"))
check("codex: one host, one call", ("-e RELAY_HOST=chatgpt.com -e RELAY_ALLOW=POST /backend-api/codex/responses -e" in " ".join(did.split()), "\nhosts \n" in out), (True, True))
check("codex: the box's variables are the placeholder alone", out.split("\nbox ")[1].split("\n")[0].startswith("-e CODEX_LOGIN=tp-placeholder-") and out.split("\nbox ")[1].split("\n")[0].count("-e "), 1)
check("codex: told of the relay by its own settings", [w for w in ('model_provider="login-relay"', 'login-relay.base_url="http://tp-relay:3129/backend-api/codex"',
      'login-relay.env_key="CODEX_LOGIN"', "login-relay.supports_websockets=false", "-m m", " hi\n") if w not in out], [])
check("codex: the leak check still knows this Mac's tokens", sorted(sh('. local/agents/codex.sh; agent_secrets "%s/home" "%s"' % (d, d))[1].split()), sorted([access, "id-token-0123456789", "refresh-token-0123456789"]))
check("codex: a sign-in the box plants is not taken for a refresh", sh('use codex; mkdir "%s/home/.codex"; echo x > "%s/home/.codex/auth.json"; agent_finish "%s/home" "%s"; ls -A "%s/home"' % (d, d, d, d, d))[1], "")
for name, env in [("TP_LOGIN_RELAY=off", {"TP_LOGIN_RELAY": "off"}), ("TP_EGRESS=off", {"TP_EGRESS": "off"})]:
    st, out, did = sh(codex + "; cmp %s/home/.codex/auth.json %s/.codex/auth.json && echo copied; agent_finish %s/home %s" % (d, d, d, d), **env)
    check(f"codex, {name}: the sign-in goes in the box as before", ("copied" in out, "chatgpt.com" in out.split("\nhosts ")[1].split("\n")[0], "login-relay" in out, did), (True, True, False, ""))
signin(access, key="sk-both-0123456789", auth_mode="chatgpt"); sh(codex)
check("codex: auth_mode says which sign-in counts, as for Codex", open(f"{d}/given").read(), access)
for more in ({}, {"auth_mode": "apikey"}):
    signin(access, key="sk-key-0123456789", **more); st, out, did = sh(codex)
    check(f"codex: an API key {more}: its own host and call, no account", (open(f"{d}/given").read(), open(f"{d}/headers").read().split("\n"), "-e RELAY_HOST=api.openai.com -e RELAY_ALLOW=POST /v1/responses -e" in " ".join(did.split()),
          'base_url="http://tp-relay:3129/v1"' in out, "sk-key" in out + did), ("sk-key-0123456789", ["OpenAI-Organization: ", "OpenAI-Project: ", ""], True, True, False))
def verdict(**env):
    st, out, _ = sh('AGENT_TIMEOUT=${T:-3600}; . local/agents/codex.sh; agent_check && echo ready', **env); return (st, out.strip())
def refused(why): return (1, f"error: {why}: run codex login")
late = refused("the Codex sign-in on this Mac has expired, or ends before a ticket could")
signin(jwt(-60)); check("codex: an expired sign-in stops the run before any ticket", verdict(), late)
check("  not without the relay: Codex renews it in the box", verdict(TP_LOGIN_RELAY="off"), (0, "ready"))
signin(jwt(11000)); check("codex: so does one that ends within a ticket", (verdict(), verdict(T="600"), verdict(T="0600"), verdict(T="08"), verdict(T="30m")), (late, *[(0, "ready")] * 3, late))
signin("opaque-token-0123456789"); check("codex: a token that does not say when it ends is taken as it is", verdict(), (0, "ready"))
nothing = refused("no token or API key in ~/.codex/auth.json")
got = []
for text in ("{}", "not json", '{"auth_mode": "apikey"}', '{"auth_mode": "somethingNew", "tokens": {}}'):
    open(f"{d}/.codex/auth.json", "w").write(text); got.append(verdict())
check("codex: a sign-in the relay cannot use says so", got, [nothing] * 4)
signin(access)
st, out, did = sh(f'sleep() {{ :; }}; use claude; relay_up "{d}" S net; echo "st=$? ${{#RELAY_ENV[@]}}"', LOGS="boom")
check("a relay that does not start: said, taken down, no box env", ("st=1 0" in out, "did not start: boom" in out, did.splitlines()[-1]), (True, True, "docker rm -f tp-relay-S"))
st, out, _ = sh('EGRESS=on; load_agent() { . "local/agents/$1.sh"; }; good() { :; }; hint() { echo "$*"; }; doctor_network "" claude; doctor_network "" codex')
agent = [l for l in out.splitlines() if l.startswith("agent (")]
check("doctor: claude and codex reach their API through the relay only", ("api.anthropic.com through the login relay" in agent[0], agent[0].count("anthropic"), "chatgpt.com through the login relay" in agent[1], agent[1].count("openai")), (True, 1, True, 0))

print(f"{fails} failed")
raise SystemExit(1 if fails else 0)
