#!/usr/bin/env python3
"""Offline tests of the wait for room in the docker VM (local/lib/room.py), against a stub docker: python3 tests/room.py

The stub keeps its state in files of one folder: vm (bytes), boxes (the label's bytes, a line each, as
`docker ps` lists them), up-<name> (the box is listed), and the switches infofail, psfail, psfail-q and
pslag (seconds a `docker ps` takes), infofail2 (how many more `docker info` fail). Every wait here is for what
is checked, up to a limit, and fails past it: none is for a fixed time. ROOM_PY names another room.py (the
mutants of tests/local.sh run this file against a copy with one safeguard removed)."""
import fcntl
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOM = os.environ.get("ROOM_PY") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "local", "lib", "room.py")
G = 1 << 30
STUB = r"""#!/bin/sh
d="$ROOM_STATE"
echo "$*" >> "$d/calls"
[ ! -f "$d/pslag" ] || [ "$1" != ps ] || sleep "$(cat "$d/pslag")"
case "$1" in
  info) [ ! -f "$d/infofail" ] || exit 1
        if [ -f "$d/infofail2" ] && [ "$(cat "$d/infofail2")" -gt 0 ]; then echo $(( $(cat "$d/infofail2") - 1 )) > "$d/infofail2"; exit 1; fi; echo $(( $(cat "$d/vm") * 1073741824 )) ;;
  ps) if [ "$2" = -q ]; then
        [ ! -f "$d/psfail-q" ] || exit 1
        n="${4#name=^/}"; n="${n%\$}"; [ ! -f "$d/up-$n" ] || echo id
      else [ ! -f "$d/psfail" ] || exit 1; cat "$d/boxes"; fi ;;
esac
"""

fails = 0
tmp = tempfile.mkdtemp(prefix="room-")


def until(cond, limit=10):
    """True once cond() is, looking again until `limit` seconds have passed."""
    end = time.monotonic() + limit
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.05)
    return cond()


def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n  want {want!r} got {got!r}"))


class Case:
    """One folder, one VM of `vm` GB, `boxes` running (bytes each), and a run (a sleeping process) the programs belong to."""

    def __init__(self, vm, boxes=()):
        self.d = tempfile.mkdtemp(dir=tmp)
        self.bin = os.path.join(self.d, "bin")
        os.mkdir(self.bin)
        with open(os.path.join(self.bin, "docker"), "w") as f:
            f.write(STUB)
        os.chmod(os.path.join(self.bin, "docker"), 0o755)
        self.put("vm", vm)
        self.put("boxes", "".join(f"{b}\n" for b in boxes))
        self.lock = os.path.join(self.d, "box.lock")
        self.record = os.path.join(self.d, "status.tsv")
        open(self.record, "w").close()
        self.run = subprocess.Popen(["sleep", "60"])
        self.procs = []

    def put(self, name, text=""):
        with open(os.path.join(self.d, name), "w") as f:
            f.write(str(text))

    def rm(self, name):
        try:
            os.remove(os.path.join(self.d, name))
        except FileNotFoundError:
            pass

    def start(self, name, gb, pid=None, lock=None):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], ROOM_STATE=self.d, TP_BOX_POLL="0.2")
        p = subprocess.Popen([sys.executable, "-I", ROOM, name, str(gb), lock or self.lock, str(pid or self.run.pid), self.record],
                             env=env, stderr=subprocess.PIPE, text=True)
        self.procs.append(p)
        return p

    def finish(self, p, limit=5):
        """(exit status, stderr), or (None, "") when the program is still going after `limit` seconds."""
        try:
            err = p.communicate(timeout=limit)[1]   # the child must not keep the pipe open either
        except subprocess.TimeoutExpired:
            p.kill()
            p.communicate()
            return None, ""
        return p.returncode, err

    def lock_free(self):
        with open(self.lock, "a") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return False
        return True

    def free_within(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if self.lock_free():
                return True
            time.sleep(0.05)
        return False

    def stop_run(self):
        self.run.kill()
        self.run.wait()

    def starts(self):
        try:
            return open(os.path.join(self.d, "calls")).read().count("\n")
        except FileNotFoundError:
            return 0

    def close(self):
        self.stop_run()
        for p in self.procs:
            if p.poll() is None:
                p.kill()
                p.wait()


def rows(c):
    return [r.split("\t", 1)[1] for r in open(c.record).read().splitlines() if r.startswith("waiting\t")]


# --- a run that fits goes on at once, and its lock is let go once docker lists the box ----------------
c = Case(16, [6 * G])
t0 = time.monotonic()
st, err = c.finish(c.start("tp-a", 4))
check("fits: ends with 0 and says nothing", (st, err), (0, ""))
check("fits: at once", time.monotonic() - t0 < 5, True)
check("fits: the lock is held until docker lists the box", c.lock_free(), False)
c.put("up-tp-a")
check("fits: and let go once it does", c.free_within(2), True)
check("fits: no row in the record", rows(c), [])
c.close()

# --- no room: it waits, says so once, and goes on by itself ------------------------------------------
c = Case(7, [6 * G])
p = c.start("tp-b", 7)
check("no room: the record says what for", until(lambda: rows(c)) and rows(c), ["7 of the VM's 7 GB are in use by running boxes, this one needs 7"])
check("no room: still waiting", p.poll(), None)
c.put("boxes")
st, err = c.finish(p)
check("no room: goes on when there is room", st, 0)
check("no room: said once, on stderr", err.count("waiting for room in the VM: 7 of the VM's 7 GB are in use by running boxes, this one needs 7"), 1)
check("no room: the record's wait is cleared", rows(c)[-1], "")
c.close()

# --- a container that is not the runner's is not counted ---------------------------------------------
c = Case(7)
c.put("boxes", "\n<no value>\n")
check("not the runner's: no wait", c.finish(c.start("tp-c", 7))[0], 0)
c.close()

# --- two at once: one takes the room, the other waits for the lock, neither forever ----------------------
c = Case(7)
p1, p2 = c.start("tp-d1", 6), c.start("tp-d2", 6)
until(lambda: p1.poll() == 0 or p2.poll() == 0)
first = p1 if p1.poll() == 0 else p2
other = p2 if first is p1 else p1
check("two at once: one goes on", first.poll(), 0)
check("two at once: the other waits", other.poll(), None)
c.put("up-tp-d1"); c.put("up-tp-d2"); c.put("boxes", f"{6 * G}\n")
check("two at once: it gets the lock and waits for the running box", until(lambda: any("in use" in r for r in rows(c))), True)
check("two at once: it still waits for the running box", other.poll(), None)
c.put("boxes")
st, err = c.finish(other)
check("two at once: and goes on when it ends", st, 0)
check("two at once: said what it waited for", "waiting for room in the VM" in err, True)
c.close()

# --- the lock is held while docker does not list the box, and not longer than 10 seconds ---------------
c = Case(16)
c.put("psfail-q")
t0 = time.monotonic()
check("ps fails after the start: it goes on", c.finish(c.start("tp-e", 3))[0], 0)
check("ps fails after the start: the lock is let go after 10 seconds, not before", (c.free_within(14), time.monotonic() - t0 >= 9.5), (True, True))
c.close()

# --- the box's client ended and docker never listed it: the lock is let go within a second -------------------
c = Case(16)
c.put("psfail-q")
check("client ended: it goes on", c.finish(c.start("tp-n", 3))[0], 0)
check("client ended: the file is made once it holds the lock", os.path.exists(c.lock + ".tp-n"), True)
check("client ended: the lock is held until the file is removed", c.lock_free(), False)
time.sleep(1)
check("a second after the fork the lock is still held", c.lock_free(), False)
os.remove(c.lock + ".tp-n")
check("client ended: the lock is free within a second", c.free_within(1), True)
c.close()

# --- nothing is left behind, and a name used again waits for nobody's file --------------------------------
c = Case(16)
for i in range(5):
    open(f"{c.lock}.old-{i}", "w").close()   # files of an earlier time beside the lock
    os.utime(f"{c.lock}.old-{i}", (1, 1))
c.put("psfail-q")
c.finish(c.start("tp-s", 3))
os.remove(c.lock + ".tp-s")
check("reused name: the first holder lets go", c.free_within(1), True)
t0 = time.monotonic()
st, _ = c.finish(c.start("tp-s", 3))
check("reused name: the next one holds its own lock, with no wait", (st, time.monotonic() - t0 < 5), (0, True))
check("reused name: its file is its own", os.path.exists(c.lock + ".tp-s"), True)
os.remove(c.lock + ".tp-s")
check("reused name: and the lock goes with it", c.free_within(1), True)
check("old files beside the lock stay as they are", sorted(f for f in os.listdir(c.d) if ".old-" in f), [f"box.lock.old-{i}" for i in range(5)])
c.put("psfail-q"); c.rm("up-tp-s")
c.finish(c.start("tp-s2", 3))
c.put("up-tp-s2"); c.rm("psfail-q")
check("the holder removes its file when docker lists the box", until(lambda: not os.path.exists(c.lock + ".tp-s2"), 3), True)
c.close()

# several at once beside old files: none fails, and they go on one after another
c = Case(16)
for i in range(20):
    open(f"{c.lock}.done-old-{i}", "w").close()
    os.utime(f"{c.lock}.done-old-{i}", (1, 1))
c.put("psfail-q")
ps = [c.start(f"tp-m{i}", 3) for i in range(6)]
def release_all():   # each box's client ends once its box has started
    for i in range(6):
        try:
            os.remove(f"{c.lock}.tp-m{i}")
        except FileNotFoundError:
            pass
    return all(p.poll() == 0 for p in ps)
check("several at once: all go on, one after another", until(release_all, 30), True)
check("several at once: no failure said", any("no room check" in (p.stderr.read() or "") for p in ps), False)
c.close()

# --- a run handed to another parent (a zombie) while room.py waits ends it ----------------------------------
c = Case(7, [6 * G])
mid = subprocess.Popen(["sh", "-c", f'"{sys.executable}" -I "{ROOM}" tp-z 7 "{c.lock}" {c.run.pid} "{c.record}" 2>/dev/null & echo $!; wait'],
                       env=dict(os.environ, PATH=c.bin + os.pathsep + os.environ["PATH"], ROOM_STATE=c.d, TP_BOX_POLL="0.2"),
                       stdout=subprocess.PIPE, text=True)
rpid = int(mid.stdout.readline())
until(lambda: rows(c))
os.kill(mid.pid, signal.SIGKILL)   # its parent goes, the run's pid lives
mid.wait()
def gone(pid):
    try:
        os.kill(pid, 0)
        return False
    except ProcessLookupError:
        return True


def ended(pid):
    """Gone, or a zombie nobody reaps (a container without an init); without /proc only `gone` can say."""
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rpartition(")")[2].split()[0] == "Z"
    except OSError:
        return False


check("parent changed while waiting: room.py ends though the run lives", until(lambda: gone(rpid) or ended(rpid), 5), True)
c.close()

# --- a docker ps that takes long is stopped after its limit, not waited for ------------------------------
c = Case(16)
c.finish(c.start("tp-p", 3))
n = c.starts()
c.put("pslag", 5)
until(lambda: c.starts() > n)   # its child is in a docker ps that takes 5 seconds
os.remove(c.lock + ".tp-p")
check("slow ps: the limit stops it, so the marker is seen well before it answers", c.free_within(3.5), True)
c.close()

# --- the lock unusable: said, exit 1, the box starts without the wait -------------------------------------
c = Case(16)
st, err = c.finish(c.start("tp-q", 3, lock=os.path.join(c.d, "none", "box.lock")))
check("lock folder missing: exit 1, said", (st, "no room check" in err), (1, True))
c.close()

# --- docker's answer is asked for up to three times -------------------------------------------------------
c = Case(16)
c.put("infofail2", 2)
st, err = c.finish(c.start("tp-r", 3))
check("docker info fails twice: the third answer is taken", (st, "is not known" in err), (0, False))
c.close()

# --- the run's pid gone: it ends within a second, in every phase, and the lock with it ------------------
c = Case(7, [6 * G])
p = c.start("tp-f", 7)
until(lambda: rows(c))
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone, waiting for room: ends within seconds", (st is not None and st != 0, time.monotonic() - t0 < 5), (True, True))
check("run gone, waiting for room: the lock is free", c.lock_free(), True)
c.close()

c = Case(16)
other = c.start("tp-g1", 3)
c.finish(other)
p = c.start("tp-g2", 3)   # waits for the lock the first one holds
until(lambda: rows(c))
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone, waiting for the lock: ends within seconds", (st is not None, time.monotonic() - t0 < 5), (True, True))
check("run gone, holding the lock: it is let go within seconds", c.free_within(5), True)
c.close()

c = Case(7, [6 * G])
c.put("pslag", 5)   # a docker ps that takes long
p = c.start("tp-h", 7)
until(lambda: c.starts() > 1)   # its docker ps is going
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone in a slow docker: ends well before docker does", (st is not None, time.monotonic() - t0 < 4), (True, True))
c.close()

c = Case(16)
check("slow ps while it holds: it goes on", c.finish(c.start("tp-i", 3))[0], 0)
n = c.starts()
c.put("pslag", 5)   # its child is asking docker ps, which takes long
until(lambda: c.starts() > n)
c.stop_run()
check("slow ps while it holds: the run's end frees the lock well before docker answers", c.free_within(4), True)
c.close()

# --- a "digit" that int() cannot read does not stop the check ---------------------------------------------
c = Case(16)
c.put("boxes", "\u00b2\n")
check("not a decimal: the label is skipped", c.finish(c.start("tp-u", 3))[0], 0)
c.put("vm", "\u00b2")
st, err = c.finish(c.start("tp-u2", 3))
check("not a decimal VM size: said, exit 1 (never a traceback)", (st, "Traceback" in err), (1, False))
c.close()

# --- docker silent: said; exit 1 (or 0, once it has the lock) and the box starts without the wait ------------------------------
c = Case(7, [6 * G])
c.put("infofail")
st, err = c.finish(c.start("tp-j", 6))
check("docker info fails: exit 1", st, 1)
check("docker info fails: asked again, then said", ("asking again" in err, "is not known" in err), (True, True))
c.close()
c = Case(7, [6 * G])
c.put("psfail")
st, err = c.finish(c.start("tp-k", 6))
check("docker ps fails: it goes on, saying so", (st, "what runs: asking again" in err, "is not known" in err), (0, True, True))
c.put("up-tp-k")
check("docker ps fails: the lock is let go once the box is listed", c.free_within(2), True)
c.close()

# --- a box the VM can never hold does not wait --------------------------------------------------------
c = Case(7, [6 * G])
st, err = c.finish(c.start("tp-l", 9))
check("larger than the VM: exit 1, said", (st, "more than the VM's 7 GB" in err), (1, True))
c.close()

# --- it never stops or removes anything ----------------------------------------------------------------
c = Case(7, [6 * G])
p = c.start("tp-m", 7)
until(lambda: rows(c))
c.put("boxes")
c.finish(p)
calls = open(os.path.join(c.d, "calls")).read().splitlines()
check("only info and ps are asked of docker", sorted({x.split()[0] for x in calls}), ["info", "ps"])
c.close()

shutil.rmtree(tmp, ignore_errors=True)
print(f"\n{fails} failed" if fails else "\nall passed")
sys.exit(1 if fails else 0)
