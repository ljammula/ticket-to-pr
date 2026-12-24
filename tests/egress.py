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

async def via_upstream(ips, answer=b"HTTP/1.1 200 OK"):
    """CONNECT internal.example.com:443 through egress.py chained to a fake upstream that answers with
    answer, with the name resolving here to ips: (the status line the box gets, CONNECT lines the
    upstream saw, last log line)."""
    seen = []
    async def upstream(r, w):
        seen.append((await r.readuntil(b"\r\n\r\n")).split(b"\r\n", 1)[0].decode())
        w.write(answer + b"\r\n\r\n"); await w.drain(); w.close()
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
# The dev's own proxy says no to a host the list allowed: its refusal, logged and answered apart from the lock's.
st, seen, last = asyncio.run(via_upstream(["93.184.216.34"], b"HTTP/1.1 403 Forbidden"))
check("upstream refused: logged as the upstream's refusal, with its status", (last["decision"], last["reason"], last["upstream_status"]),
      ("deny", "upstream refused", "403"))
check("upstream refused: the box is told it was the upstream proxy", st, "HTTP/1.1 502 Upstream Proxy Refused")
st, seen, last = asyncio.run(via_upstream(["93.184.216.34"], b"garbage"))
check("upstream refused: an odd answer is a refusal too, status unknown", (last["reason"], last["upstream_status"]), ("upstream refused", "?"))
st, seen, last = asyncio.run(via_upstream(["93.184.216.34"], b"HTTP/1.1 2000 OK"))
check("upstream refused: only 200 counts as yes", (last["reason"], last["upstream_status"]), ("upstream refused", "?"))

os.remove(f"{d}/allow")
check("missing file allows nothing", decide("api.anthropic.com"), None)

# The shell side, offline: what the repo's compose file may ask for, the agents' secrets for the leak
# check, the plan folder's cleaning, and ticket-to-pr clean next to a running run.
import shutil, subprocess
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
def sh(script, **env):
    """Run script in bash with the runner's libraries sourced: (exit code, stdout + stderr)."""
    pre = ". local/lib/box.sh; . local/lib/egress.sh; . local/lib/doctor.sh; . local/lib/plan.sh; "
    p = subprocess.run(["bash", "-c", pre + script], cwd=ROOT, capture_output=True, text=True,
                       env={**os.environ, **env})
    return p.returncode, p.stdout + p.stderr

has_compose = shutil.which("docker") and subprocess.run(["docker", "compose", "version"], capture_output=True).returncode == 0
if not has_compose:
    print("n/a  compose checks: no docker compose here (not counted)")
else:
    repo = f"{d}/repo"
    for sub in (".ticket-to-pr/kit", "data", ".git", "nested/.git", "deep/a/.GIT"):
        os.makedirs(f"{repo}/{sub}", exist_ok=True)
    def compose(y):
        """compose_check on y (nothing starts): "ok", or the refusal lines."""
        open(f"{d}/c.yml", "w").write(y)
        code, out = sh(f'compose_check "{d}/c.yml" tpw5 "{repo}" >/dev/null')
        return "ok" if code == 0 else "refused: " + " | ".join(l.strip() for l in out.splitlines()[1:])
    svc = "services:\n  db:\n    image: alpine\n"
    check("compose: a database with its volume, repo binds, tmpfs, env, ports and a healthcheck is fine",
          compose(svc + "    volumes: ['../data:/d', './kit:/k', 'dbdata:/var/lib/db']\n    tmpfs: [/run]\n"
                  "    environment: {A: b}\n    ports: ['5432:5432']\n    healthcheck: {test: [CMD, 'true']}\n"
                  "volumes:\n  dbdata: {}\n"), "ok")
    for name, y, why in [
        ("a bind of the repo root (its .git)", svc + "    volumes: ['..:/src']\n", f"bind mount {repo} is the repo itself"),
        ("a bind into .git", svc + "    volumes: ['../.git:/g']\n", "holds a .git"),
        ("a bind into .GIT (a Mac disk ignores case)", svc + "    volumes: ['../.GIT/config:/g']\n", "holds a .git"),
        ("a bind of a folder holding a nested .git", svc + "    volumes: ['../nested:/n']\n", "holds a .git"),
        ("a bind of a folder holding a .GIT deeper down", svc + "    volumes: ['../deep:/n']\n", "holds a .git"),
        ("a bind outside the repo", svc + "    volumes: ['/etc:/e']\n", "outside the repo"),
        ("the docker socket", svc + "    volumes: ['/var/run/docker.sock:/s']\n", "socket"),
        ("build", "services:\n  db:\n    build: .\n", "build: not allowed"),
        ("build with network host", svc + "    build: {context: ., network: host}\n", "build: not allowed"),
        ("pull_policy build", svc + "    pull_policy: build\n", "pull_policy build"),
        ("a named volume (any volume on this machine)", svc + "    volumes: ['vol:/v']\nvolumes:\n  vol: {name: someones-data}\n", "volume vol: named"),
        ("an external volume", svc + "    volumes: ['vol:/v']\nvolumes:\n  vol: {external: true}\n", "volume vol: named"),
        ("a service with the login relay's name", "services:\n  tp-relay:\n    image: alpine\n", "a name the runner uses"),
        ("a service with the login relay's hostname (Docker's DNS answers to it)", svc + "    hostname: TP-Relay.\n", "a name the runner uses"),
        ("a service with the egress proxy's hostname", svc + "    hostname: egress\n", "a name the runner uses"),
        ("a named network (another run's)", svc + "    networks: [n]\nnetworks:\n  n: {name: tp-int-other}\n", "network n: named"),
        ("device_cgroup_rules", svc + "    device_cgroup_rules: ['b 254:* r']\n", "device_cgroup_rules: not allowed"),
        ("cgroup_parent", svc + "    cgroup_parent: x\n", "cgroup_parent: not allowed"),
        ("pid host", svc + "    pid: host\n", "pid: not allowed"),
        ("ipc host", svc + "    ipc: host\n", "ipc: not allowed"),
        ("userns_mode host", svc + "    userns_mode: host\n", "userns_mode: not allowed"),
        ("security_opt", svc + "    security_opt: ['seccomp:unconfined']\n", "security_opt: not allowed"),
        ("cap_add", svc + "    cap_add: [NET_ADMIN]\n", "cap_add: not allowed"),
        ("sysctls", svc + "    sysctls: {net.ipv4.ip_forward: 1}\n", "sysctls: not allowed"),
        ("extra_hosts (host-gateway)", svc + "    extra_hosts: ['h:host-gateway']\n", "extra_hosts: not allowed"),
        ("privileged", svc + "    privileged: true\n", "privileged: not allowed"),
        ("devices", svc + "    devices: ['/dev/null:/dev/x']\n", "devices: not allowed"),
        ("a logging driver (the daemon sends the logs)", svc + "    logging: {driver: syslog}\n", "logging: not allowed"),
        ("network_mode host", svc + "    network_mode: host\n", "network_mode host"),
        ("network_mode bridge", svc + "    network_mode: bridge\n", "network_mode bridge"),
        ("an env_file outside the repo", svc + "    env_file: [/etc/hostname]\n", "env_file /etc/hostname"),
        ("an env_file in .git", svc + "    env_file: [../.git/config]\n", "holds a .git"),
        ("GPU devices through deploy", svc + "    deploy: {resources: {reservations: {devices: [{capabilities: [gpu]}]}}}\n", "deploy devices"),
    ]:
        got = compose(y)
        check("compose refuses " + name, why in got, True)
        if why not in got: print("  got " + got)

# agent_secrets (the leak check's list): every token the agent's sign-in puts in the box, nothing else.
fh = f"{d}/home"; os.makedirs(f"{fh}/.codex"); os.makedirs(f"{d}/box/.codex"); os.makedirs(f"{d}/run")
json.dump({"OPENAI_API_KEY": None, "last_refresh": "2026-12-16", "tokens": {"account_id": "acct-not-secret",
           "id_token": "eyJ-id-token-1234567890", "access_token": "eyJ-access-1234567890", "refresh_token": "rt-refresh-1234567890"}},
          open(f"{fh}/.codex/auth.json", "w"))
json.dump({"tokens": {"access_token": "eyJ-refreshed-in-box-123", "account_id": "acct-not-secret"}}, open(f"{d}/box/.codex/auth.json", "w"))
code, out = sh(f'. local/agents/codex.sh; agent_secrets "{d}/box" "{d}/run"', HOME=fh)
check("agent_secrets codex: the tokens in auth.json and the box's refresh, not the account id",
      sorted(out.split()), sorted(["eyJ-id-token-1234567890", "eyJ-access-1234567890", "rt-refresh-1234567890", "eyJ-refreshed-in-box-123"]))
os.makedirs(f"{d}/elsewhere"); json.dump({"tokens": {"access_token": "not-the-box-s-own"}}, open(f"{d}/elsewhere/auth.json", "w"))
shutil.rmtree(f"{d}/box/.codex"); os.symlink(f"{d}/elsewhere", f"{d}/box/.codex")
code, out = sh(f'. local/agents/codex.sh; agent_secrets "{d}/box" "{d}/run"', HOME=fh)
check("agent_secrets codex: a .codex link the box planted is not read", "not-the-box-s-own" in out, False)
code, out = sh('. local/agents/claude.sh; agent_secrets', CLAUDE_CODE_OAUTH_TOKEN="sk-ant-oat01-fake-token")
check("agent_secrets claude: its token", out.split(), ["sk-ant-oat01-fake-token"])
code, out = sh('. local/agents/copilot.sh; agent_secrets', COPILOT_GITHUB_TOKEN="github_pat_fake_123456")
check("agent_secrets copilot: its token", out.split(), ["github_pat_fake_123456"])
code, out = sh('. local/agents/opencode.sh; agent_secrets; TP_LOCAL_MODEL_KEY=; agent_secrets', TP_LOCAL_MODEL_KEY="local-model-key-123")
check("agent_secrets opencode: the server key when set, nothing when not", out.split(), ["local-model-key-123"])
code, out = sh('. local/agents/pi.sh; agent_secrets; TP_LOCAL_MODEL_KEY=; agent_secrets', TP_LOCAL_MODEL_KEY="local-model-key-123")
check("agent_secrets pi: the server key when set, nothing when not", out.split(), ["local-model-key-123"])
code, out = sh('. local/agents/external.sh; agent_secrets; echo "rc=$?"; TP_EXTERNAL_SECRETS="MY_KEY bad-name" agent_secrets',
               MY_KEY="dev-set-secret-123")
check("agent_secrets external: nothing unless the dev names env vars", out.split(), ["rc=0", "dev-set-secret-123"])

# plan.sh: the plan folder the agent wrote loses links and any nested .git before it reaches your
# checkout; a planning step whose git add fails is a failure, not "nothing changed".
w = f"{d}/plan-work"; pd = ".agents/artifacts/t-1"
os.makedirs(f"{w}/{pd}/planted/.git/hooks"); os.makedirs(f"{w}/{pd}/x/.GIT"); os.makedirs(f"{w}/{pd}/gf")
open(f"{w}/{pd}/planted/.git/config", "w").write("[core]\n\tfsmonitor = touch /tmp/pwned\n")
open(f"{w}/{pd}/gf/.git", "w").write("gitdir: /tmp/elsewhere\n")
open(f"{w}/{pd}/design.md", "w").write("plan\n"); os.symlink("/etc/passwd", f"{w}/{pd}/link")
code, out = sh(f'plain_tree "{w}" "{pd}" && cd "{w}/{pd}" && find . | sort | paste -sd" " -')
check("plain_tree: nested .git dirs (any case), gitfiles and links go; the plan stays", (code, out.strip()),
      (0, ". ./design.md ./gf ./planted ./x"))
genv = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}
subprocess.run(["git", "init", "-q", w]); subprocess.run(["git", "-C", w, "commit", "-q", "--allow-empty", "-m", "base"], env=genv)
open(f"{w}/{pd}/structure-outline.md", "w").write("x\n")
code, out = sh(f'plan_only "{w}" HEAD "{pd}"')
check("plan_only: a plan alone passes", code, 0)
open(f"{w}/.git/index.lock", "w").close()
code, out = sh(f'plan_only "{w}" HEAD "{pd}"')
check("plan_only: a failed git add fails the step", (code, "cannot stage it" in out), (1, True))
os.remove(f"{w}/.git/index.lock")

# ticket-to-pr clean while another run is going: what is stamped before the oldest running run
# started goes, the rest (a live.sh run's services among it) stays. Docker is stubbed: nothing real goes.
stub = ('docker() { case "$1 $2" in "ps -a") printf "tp-egress-20200101-000000-31\\ntp-live-20200101-000000-db-1\\n'
        'tp-live-29990101-000000-db-1\\ntp-eval-123-x\\n" ;; "network ls") printf "tp-live-20200101-000000_default\\n'
        'tp-live-29990101-000000_default\\n" ;; "volume ls") printf "tp-gate-cache\\n" ;; *) echo "did: $*" >> "$DID" ;; esac; }; ')
code, out = sh(stub + 'others_since() { echo 60; }; clean_leftovers; cat "$DID"', DID=f"{d}/did1")
check("clean next to a running run: only what predates it goes",
      [l for l in out.splitlines() if l.startswith("did:")],
      ["did: rm -f -v tp-egress-20200101-000000-31", "did: rm -f -v tp-live-20200101-000000-db-1",
       "did: network rm tp-live-20200101-000000_default"])
code, out = sh(stub + 'others_since() { :; }; clean_leftovers; cat "$DID"', DID=f"{d}/did2")
check("clean with no run going: every stamped leftover goes", sum(l.startswith("did:") for l in out.splitlines()), 5)
code, out = sh('(exec -a "bash local/live.sh --yes repo 1" sleep 20 &); sleep 1; others_running && echo live-seen')
check("others_running: a live.sh run elsewhere counts", "live-seen" in out, True)
subprocess.run(["pkill", "-f", "^bash local/live.sh --yes repo 1"])
code, out = sh('(exec -a "bash eval/score.sh x" sleep 20 &); sleep 1; others_running && echo eval-seen')
check("others_running: an eval run elsewhere counts", "eval-seen" in out, True)
subprocess.run(["pkill", "-f", "^bash eval/score.sh x"])
print(f"{fails} failed"); sys.exit(1 if fails else 0)
