#!/usr/bin/env python3
"""Room in the docker VM for a new box (box_run, local/lib/box.sh).

  room.py <box name> <GB the box needs, services included> <lock file> <pid of the run> [<record file>]

Takes the lock, waits until the running boxes (docker ps, by the label ticket-to-pr.box: their memory
in bytes, each with 1 GB for its services) and this one fit in the VM, and says once on stderr what it
waits for (the record file, when it exists, gets a `waiting` row for `ticket-to-pr status`, empty when
the wait is over). When there is room it forks: the first process ends with 0 and the shell starts the
box; the child keeps the lock until docker lists the box, the shell says the box's client ended (the file
<lock>.<box name>, which the child makes once it holds the lock and the shell removes), the run's pid is
gone, or 10 seconds have passed. The lock is no descriptor of any process but these two (Python closes it for each child it
starts), and the program ends by itself, within a second, once the run's pid is gone, in every phase.
Any other end (docker silent, the lock unusable, a box the VM can never hold): said on stderr, exit 1;
the box then starts without the wait. TP_BOX_POLL: seconds between looks (1).
"""
import fcntl
import os
import signal
import subprocess
import sys
import time

GB = 1 << 30
POLL = float(os.environ.get("TP_BOX_POLL", "1"))
HOLD = 10      # seconds the child keeps the lock at most
TRIES = 3      # asks of docker before the room counts as not known


class Gone(Exception):
    """The run's pid is gone: nobody waits for this any more."""


def say(text):
    print(text, file=sys.stderr, flush=True)


PARENT = None   # the parent at the start, while the program waits; None in the child that holds the lock (it loses its parent at once)


def alive(pid):
    """False when the run's pid is gone, or, while waiting, when this process was handed to another parent (a zombie run)."""
    if PARENT is not None and os.getppid() != PARENT:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def nap(pid, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if not alive(pid):
            raise Gone
        time.sleep(min(0.1, max(end - time.monotonic(), 0)))


def docker(pid, *args, limit=10):
    """docker's output, or None when it fails or takes over `limit` seconds."""
    try:
        p = subprocess.Popen(("docker",) + args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                             start_new_session=True)
    except OSError:
        return None
    end = time.monotonic() + limit
    while True:
        try:
            out, _ = p.communicate(timeout=0.1)
            return out if p.returncode == 0 else None
        except subprocess.TimeoutExpired:
            if time.monotonic() > end or not alive(pid):
                os.killpg(p.pid, signal.SIGKILL)   # with what it started: they hold its pipe
                p.communicate()
                if not alive(pid):
                    raise Gone
                return None


def asked(pid, what, fn):
    """fn's answer, asking up to TRIES times POLL apart; None when docker never answers."""
    for i in range(TRIES):
        out = fn(pid)
        if out is not None:
            return out
        if i == 0:
            say(f"docker did not tell {what}: asking again")
        if i < TRIES - 1:
            nap(pid, POLL)
    return None


def vm_gb(pid):
    out = docker(pid, "info", "--format", "{{.MemTotal}}")
    if out is None or not out.strip().isdecimal():
        return None
    return (int(out) + GB // 2) // GB or None


def used_gb(pid):
    out = docker(pid, "ps", "--filter", "label=ticket-to-pr.box", "--format", '{{.Label "ticket-to-pr.box"}}')
    if out is None:
        return None
    return sum((int(b) + GB - 1) // GB + 1 for b in out.split() if b.isdecimal())


class Note:
    """What the run waits for: said once on stderr, and each change in the record file."""

    def __init__(self, record):
        self.record, self.text, self.said = record, "", False

    def __call__(self, text):
        if text and not self.said:
            say(f"waiting for room in the VM: {text} (TP_BOX_WAIT=off to start at once)")
            self.said = True
        if text == self.text:
            return
        self.text = text
        if self.record and os.path.isfile(self.record):
            with open(self.record, "a") as f:
                f.write("waiting\t" + " ".join(text.split()) + "\n")


def wait_for_room(name, need, lock, pid, record):
    """Holds the lock, with room for the box; returns the lock's descriptor, or None where there is nothing to wait for."""
    vm = asked(pid, "the VM's memory", vm_gb)
    if vm is None:
        say("the room in the VM is not known: starting the box without waiting")
        return None
    if need > vm:
        say(f"the box needs {need} GB, more than the VM's {vm} GB: starting it without waiting")
        return None
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o644)   # not inherited by a child
    note = Note(record)
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            note("another run's box starts first")
            nap(pid, POLL)
    while True:
        used = asked(pid, "what runs", used_gb)
        if used is None:
            say("the room in the VM is not known: starting the box without waiting")
            break
        if used + need <= vm:
            break
        note(f"{used} of the VM's {vm} GB are in use by running boxes, this one needs {need}")
        nap(pid, POLL)
    note("")
    return fd


def marker(lock, name):
    return f"{lock}.{name}"


def take_marker(path):
    """True once, when the shell has said the box's client ended."""
    try:
        os.remove(path)
    except FileNotFoundError:
        return False
    return True


def hold(name, pid, done):
    """Until docker lists the box, its client ended (the `done` file), the run is gone or HOLD seconds have passed."""
    end = time.monotonic() + HOLD
    while time.monotonic() < end:
        if not os.path.exists(done):
            return
        out = docker(pid, "ps", "-q", "--filter", f"name=^/{name}$", limit=1)
        if out and out.strip():
            return
        nap(pid, 0.1)


def main(argv):
    global PARENT
    PARENT = os.getppid()
    name, need, lock, pid = argv[1], int(argv[2]), argv[3], int(argv[4])
    record = argv[5] if len(argv) > 5 else ""
    done = marker(lock, name)
    try:
        fd = wait_for_room(name, need, lock, pid, record)
        if fd is None:
            return 1
        open(done, "w").close()
        if os.fork():
            os._exit(0)
        PARENT = None
        null = os.open(os.devnull, os.O_RDWR)   # the child is nobody's output: no pipe of the shell's stays open in it
        for std in (0, 1, 2):
            os.dup2(null, std)
        os.closerange(3, fd)
        os.closerange(fd + 1, 4096)
        try:
            hold(name, pid, done)
        finally:
            take_marker(done)
    except Gone:
        return 1
    except OSError as e:
        say(f"no room check ({e}): starting the box without waiting")
        return 1
    os._exit(0)


if __name__ == "__main__":
    if len(sys.argv) < 5:
        sys.exit(__doc__)
    sys.exit(main(sys.argv))
