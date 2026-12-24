#!/usr/bin/env python3
"""Offline tests of the wait for room in the docker VM (local/lib/room.py), against a stub docker: python3 tests/room.py

The stub keeps its state in files of one folder: vm (bytes), boxes (the label's bytes, a line each, as
`docker ps` lists them), up-<name> (the box is listed), and the switches infofail, psfail, psfail-q and
pslag (seconds a `docker ps` takes). Every wait here has a limit and fails past it."""
import fcntl
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOM = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "local", "lib", "room.py")
G = 1 << 30
STUB = r"""#!/bin/sh
d="$ROOM_STATE"
echo "$*" >> "$d/calls"
[ ! -f "$d/pslag" ] || [ "$1" != ps ] || sleep "$(cat "$d/pslag")"
case "$1" in
  info) [ ! -f "$d/infofail" ] || exit 1; echo $(( $(cat "$d/vm") * 1073741824 )) ;;
  ps) if [ "$2" = -q ]; then
        [ ! -f "$d/psfail-q" ] || exit 1
        n="${4#name=^/}"; n="${n%\$}"; [ ! -f "$d/up-$n" ] || echo id
      else [ ! -f "$d/psfail" ] || exit 1; cat "$d/boxes"; fi ;;
esac
"""

fails = 0
tmp = tempfile.mkdtemp(prefix="room-")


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

    def start(self, name, gb, pid=None):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], ROOM_STATE=self.d, TP_BOX_POLL="0.2")
        p = subprocess.Popen([sys.executable, "-I", ROOM, name, str(gb), self.lock, str(pid or self.run.pid), self.record],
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
check("fits: at once", time.monotonic() - t0 < 2, True)
check("fits: the lock is held until docker lists the box", c.lock_free(), False)
c.put("up-tp-a")
check("fits: and let go once it does", c.free_within(2), True)
check("fits: no row in the record", rows(c), [])
c.close()

# --- no room: it waits, says so once, and goes on by itself ------------------------------------------
c = Case(7, [6 * G])
p = c.start("tp-b", 7)
time.sleep(1)
check("no room: still waiting", p.poll(), None)
check("no room: the record says what for", rows(c), ["7 of the VM's 7 GB are in use by running boxes, this one needs 7"])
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
time.sleep(1)
first = p1 if p1.poll() == 0 else p2
other = p2 if first is p1 else p1
check("two at once: one goes on", first.poll(), 0)
check("two at once: the other waits", other.poll(), None)
c.put("up-tp-d1"); c.put("up-tp-d2"); c.put("boxes", f"{6 * G}\n")
time.sleep(0.5)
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

# --- the run's pid gone: it ends within a second, in every phase, and the lock with it ------------------
c = Case(7, [6 * G])
p = c.start("tp-f", 7)
time.sleep(0.6)
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone, waiting for room: ends within a second", (st is not None and st != 0, time.monotonic() - t0 < 1.2), (True, True))
check("run gone, waiting for room: the lock is free", c.lock_free(), True)
c.close()

c = Case(16)
other = c.start("tp-g1", 3)
c.finish(other)
p = c.start("tp-g2", 3)   # waits for the lock the first one holds
time.sleep(0.6)
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone, waiting for the lock: ends within a second", (st is not None, time.monotonic() - t0 < 1.2), (True, True))
check("run gone, holding the lock: it is let go within a second", c.free_within(1.2), True)
c.close()

c = Case(7, [6 * G])
c.put("pslag", 5)   # a docker ps that takes long
p = c.start("tp-h", 7)
time.sleep(0.6)
c.stop_run()
t0 = time.monotonic()
st, _ = c.finish(p, 3)
check("run gone in a slow docker: ends within a second", (st is not None, time.monotonic() - t0 < 1.5), (True, True))
c.close()

c = Case(16)
check("slow ps while it holds: it goes on", c.finish(c.start("tp-i", 3))[0], 0)
c.put("pslag", 5)   # its child is asking docker ps, which takes long
time.sleep(0.5)
c.stop_run()
check("slow ps while it holds: the run's end frees the lock within a second", c.free_within(1.5), True)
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
time.sleep(0.5)
c.put("boxes")
c.finish(p)
calls = open(os.path.join(c.d, "calls")).read().splitlines()
check("only info and ps are asked of docker", sorted({x.split()[0] for x in calls}), ["info", "ps"])
c.close()

shutil.rmtree(tmp, ignore_errors=True)
print(f"\n{fails} failed" if fails else "\nall passed")
sys.exit(1 if fails else 0)
