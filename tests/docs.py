#!/usr/bin/env python3
"""The docs match the kit: every link leads somewhere, every option and command is in --help, every
setting is in docs/settings.md, and the skill says what each ending means. No docker, no network."""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
failed = 0


def check(what, bad):
    global failed
    failed += bool(bad)
    print(f"{'FAIL' if bad else 'ok  '} {what}{': ' + ', '.join(sorted(bad)) if bad else ''}")


def prose(path):
    """The page without its code blocks, where a # is no heading and [x](y) no link."""
    return re.sub(r"^ *```.*?^ *```", "", path.read_text(), flags=re.M | re.S)


def anchors(path):
    """GitHub's anchor for each heading: lower case, punctuation dropped, spaces as dashes."""
    heads = re.findall(r"^#+ (.+?)\s*$", prose(path), re.M)
    plain = (re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", h).lower() for h in heads)
    return {re.sub(r"[^\w\- ]", "", h).replace(" ", "-") for h in plain}


def broken(path):
    out = set()
    for link in re.findall(r"\]\(([^)\s]+)\)", re.sub(r"`[^`\n]*`", "", prose(path))):
        if re.match(r"[a-z]+:", link):
            continue
        name, _, anchor = link.partition("#")
        to = (path.parent / name).resolve() if name else path
        if not to.exists() or (anchor and to.suffix == ".md" and anchor not in anchors(to)):
            out.add(link)
    return out


files = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "*.md"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split("\n")
pages = [ROOT / f for f in files if f and not f.startswith(("local/vendor/", "examples/", "template/")) and (ROOT / f).is_file()]
check("there are pages to read", set() if len(pages) > 10 else {str(len(pages))})
for page in pages:
    check(f"links in {page.relative_to(ROOT)}", broken(page))

run = (ROOT / "local/run.sh").read_text()
usage = subprocess.run(["bash", "local/run.sh", "--help"], cwd=ROOT, capture_output=True, text=True, check=True).stdout
options = set(re.findall(r"^      (--[a-z-]+)\)", run, re.M))
commands = set(re.search(r'case "\$\{1:-\}" in ([a-z|]+)\) sub=', run).group(1).split("|"))
check("the options are read from run.sh", set() if len(options) > 10 else {str(len(options))})
check("--help names every option", {o for o in options if not re.search(re.escape(o) + r"(?![a-z-])", usage)})
check("--help names every command", {c for c in commands if f"ticket-to-pr {c}" not in usage})
check("--help is plain text", {line for line in usage.split("\n") if line.startswith("#")})

settings = (ROOT / "docs/settings.md").read_text()
config = re.findall(r'^  "(TP_[A-Z_]+)\|', (ROOT / "local/lib/config.sh").read_text(), re.M)
check("the settings are read from config.sh", set() if len(config) > 10 else {str(len(config))})
check("docs/settings.md has a row for every setting a file takes", {k for k in config if not re.search(rf"^\| `{k}` \| file", settings, re.M)})
image = re.search(r"ticket-to-pr-agent:\d+", (ROOT / "local/lib/box.sh").read_text()).group(0)
check("the docs name the image in use", {p.name for p in (ROOT / "docs/settings.md", ROOT / "INSTALL.md") if image not in p.read_text()})

states = {s.upper().replace("-", " ") for s in re.findall(r'ticket_end "?([a-z-]+)"? "', run + (ROOT / "local/lib/revise.sh").read_text() + (ROOT / "local/lib/status.sh").read_text())}
check("the endings are read from the runner", set() if len(states) > 8 else states or {"none"})
for name in ("skills/ticket-to-pr/SKILL.md", "local/README.md"):
    text = (ROOT / name).read_text()
    check(f"{name} says what each ending means", {s for s in states if f"`{s}`" not in text})

print(f"{failed} failed")
sys.exit(bool(failed))
