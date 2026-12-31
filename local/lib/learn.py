"""Collect and check proposed lessons on the host."""
import base64
import heapq
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

import rules

FILES = 3000   # GitHub lists no more files of one PR


def api(repo, endpoint, pages=False):
    opts = ["--paginate", "--slurp"] if pages else []
    if repo.count("/") == 2:
        host, repo = repo.split("/", 1)
        opts.extend(["--hostname", host])
    for attempt in range(3):   # a run makes hundreds of calls, so one hiccup does not end it
        time.sleep(attempt * 5)
        done = subprocess.run(["gh", "api", *opts, f"repos/{repo}/{endpoint}"], capture_output=True, timeout=300, check=False)
        if done.returncode == 0:
            break
    else:   # only a failure's words: gh also prints hints on calls that work
        sys.stderr.buffer.write(done.stderr)
    done.check_returncode()
    return json.loads(done.stdout)


def items(repo, endpoint):
    pages = api(repo, endpoint + "?per_page=100", True)
    if not isinstance(pages, list) or not pages:
        raise ValueError("missing pages")
    for page in pages:
        if not isinstance(page, list):
            raise ValueError("invalid page")
        yield from page


def timestamp(value):
    datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    return value


def number(value):
    if type(value) is not int or value < 0:
        raise ValueError("invalid count")
    return value


def newest(pulls):
    return heapq.nlargest(300, (
        (timestamp(p["merged_at"]), number(p["number"])) for p in pulls if p["merged_at"] is not None
    ))


def line_kind(line, last, blank):
    """The kind of block a line belongs to. <last> is the block above it, <blank> says if a blank line is between."""
    if re.match(r"\s*(?:[-*+]|\d+[.)])\s", line):
        return "list"
    if line.startswith("#"):
        return "heading"
    if line.lstrip().startswith("|"):
        return "table"
    # An item's next lines: indented, or directly under it.
    return "list" if last == "list" and (line[:1].isspace() or not blank) else "paragraph"


def blocks(body):
    """The body as (kind, text): headings, paragraphs, and whole lists and tables."""
    found = []
    kind, blank = "", True
    for line in body.splitlines(keepends=True):
        if not line.strip():
            blank = True
            if found:
                found[-1][1] += line
            continue
        now = line_kind(line, kind, blank)
        if now == kind and (now == "list" or not blank) and now != "heading":
            found[-1][1] += line
        else:
            found.append([now, line])
        kind, blank = now, False
    return found


# What is no report of a fault: "no bugs", "nothing was found", "found none", "a fixed width" and "Fixes #12".
FAULT = r"(?:found|caught|fix(?:ed|es)|bugs?|defects?|regressions?)"
NO_FAULT = re.compile(
    rf"\b(?:not|never|nothing|no|none|zero|0)(?: \w+){{0,4}}? {FAULT}\b(?: (?:were |was )?(?:found|caught)\b)?"
    rf"|\b{FAULT} ?[:=-]? ?(?:nothing|none|no|zero|0)"
    r"(?= ?(?:$|[.,;|)])| (?:\w+ )?(?:bugs?|defects?|regressions?|problems?|issues?|findings?)\b)"
    r"(?: (?:\w+ )?(?:bugs?|defects?|regressions?|problems?|issues?|findings?)\b)?"
    r"|\b(?:an?|at|with|to|for|of|in|per|use|uses|using) fixed\b"
    r"|\b(?:the|its) fixed[ -](?:size|width|height|length|limit|number|price|rate|fee|cost|point|time|order|list|set)\b"
    r"|\bfix(?:ed|es) #\d+", re.IGNORECASE)


def fault_report(text):
    # One line at a time, with single spaces: a "no" does not reach into the next line, and long blanks cost nothing.
    return any(re.search(rf"\b{FAULT}\b", NO_FAULT.sub("", " ".join(line.split())), re.IGNORECASE)
               for line in text.splitlines())


def uncommented(body):
    """The body without HTML comments, such as a PR template's hints."""
    out, at = [], 0
    while (start := body.find("<!--", at)) >= 0 and (end := body.find("-->", start)) >= 0:
        out.append(body[at:start])
        at = end + 3
    return "".join(out) + body[at:]


def descriptions(body):
    """The blocks that report a fault, each with the list or table right under it."""
    report = ""
    for kind, text in blocks(uncommented(body)):
        if report and kind in ("list", "table"):
            yield (report + text).rstrip()
            report = ""
            continue
        if report:
            yield report.rstrip()
        report = text if fault_report(text) else ""
        if kind in ("list", "table") and report:
            yield report.rstrip()
            report = ""
    if report:
        yield report.rstrip()


def author(row, marker):
    user = row.get("user")
    if not user or user["type"] != "User" or not row["body"] or row["body"].startswith(marker):
        return None
    if not re.fullmatch(r"[A-Za-z0-9_-]+", user["login"]):
        raise ValueError("invalid author")
    return user["login"]


def unix(text):
    return text.replace("\r\n", "\n")   # GitHub's web forms send CRLF, and an agent quotes a plain newline


def comments(repo, pr, marker):
    reviews = list(items(repo, f"pulls/{pr}/reviews"))
    sent = {r["id"]: timestamp(r["submitted_at"]) for r in reviews if r.get("submitted_at")}
    for row in reviews:
        if row["id"] in sent and (login := author(row, marker)):
            yield sent[row["id"]], login, unix(row["body"])
    for path in ("issues", "pulls"):
        for row in items(repo, f"{path}/{pr}/comments"):
            login = author(row, marker)
            if login:
                time = max(timestamp(row["created_at"]), sent.get(row.get("pull_request_review_id"), ""))
                yield time, login, unix(row["body"])


def pull_records(repo, marker, merged, pr):
    detail = api(repo, f"pulls/{pr}")
    files = list(items(repo, f"pulls/{pr}/files"))
    if len(files) != number(detail["changed_files"]):
        if len(files) < FILES:
            raise ValueError("incomplete files")
        return [dict(pr=pr, kind="unread")]
    if any(f["filename"] in ("rules.md", "REVIEW.md") and (number(f["additions"]) or f.get("status") == "renamed")
           for f in files):
        return []
    rows = [dict(pr=pr, kind="comment", time=time, user=user, text=body)
            for time, user, body in sorted(comments(repo, pr, marker), reverse=True)]
    if not detail["head"]["ref"].startswith("ticket/") and (user := author(detail, marker)):
        rows += [dict(pr=pr, kind="description", time=merged, user=user, text=text)
                 for text in descriptions(unix(detail["body"]))]
    return rows


def records(repo, marker, pulls):
    with ThreadPoolExecutor(8) as pool:
        for rows in pool.map(lambda pull: pull_records(repo, marker, *pull), pulls):
            yield from rows


def metadata(row):
    created = row["created_at"]
    # The runner writes its comment last, below any text of the repo's PR template.
    found = re.findall(r"^<!-- ticket-to-pr learn: (\S+) (\S+) -->\r?$", row["body"] or "", re.M)
    if not found:
        return created, []
    mark, payload = found[-1]
    try:
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", mark) or timestamp(mark) > created:
            mark = created
    except ValueError:
        mark = created
    return mark, decode_proposals(payload)


def decode_proposals(payload):
    if len(payload) > 4900:   # three 300-character UTF-8 lines plus JSON and base64
        return []
    try:
        lines = json.loads(base64.b64decode(payload, validate=True).decode())
    except (ValueError, RecursionError):
        return []
    if not isinstance(lines, list) or len(lines) > 3:
        return []
    for line in lines:
        source = citation(line)
        if not source or invalid_line(line, source):
            return []
    return lines


def citation(line):
    match = isinstance(line, str) and re.search(r" \(from PR ([0-9]+)\)$", line)
    return match.group(1) if match else None


def select_history(root, full):
    writers = set((root / "rules-writers").read_text().splitlines())
    trusted, merges = [], []
    # A merge of the last minute waits for the next run: the list may still lack another one of the same second.
    settled = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 60))
    with (root / "pages").open() as pages:
        for page in map(json.loads, pages):
            for row in page:
                number(row["number"])
                if row["candidate"] in writers:
                    trusted.append(row)
                elif row["merged_at"] is not None and timestamp(row["merged_at"]) <= settled:
                    merges.append(row)
    trusted.sort(key=lambda row: (timestamp(row["created_at"]), row["number"]), reverse=True)
    (root / "turned-down.json").write_text(json.dumps(declines(root / "base", trusted), indent=1))
    since = ""
    if trusted and not full:
        latest = trusted[0]
        cutoff, _ = metadata(latest)
        merges = [p for p in merges if timestamp(p["merged_at"]) > cutoff]
        since = f" since rules PR {latest['number']} (--full reads the last 300)"
    selected = newest(merges)
    print(f"Reading {len(selected)} PRs merged{since}" if selected else f"No PRs merged{since}", flush=True)
    if len(merges) > len(selected):
        print(f"Left out {len(merges) - len(selected)} older PRs", flush=True)
    (root / "mark").write_text(selected[0][0] if selected else "")
    return selected


def history(repo, marker, run, full):
    root = Path(run)
    pulls = select_history(root, full == "1")
    authors = set()
    with (root / "history.jsonl").open("w") as out:
        for record in records(repo, marker, pulls):
            if "user" in record:
                authors.add(record["user"])
            print(json.dumps(record), file=out)
    (root / "authors").write_text("".join(user + "\n" for user in sorted(authors)))


def bounded(rows, over):
    """The rows that fit, newest first. <over> gets the PRs whose text was cut or left out, by kind."""
    remaining = {"comment": 100000, "description": 100000}
    last, available = None, 0
    for row in rows:
        pr, kind, text = row["pr"], row["kind"], row["text"]
        if pr != last:
            last, available = pr, 2000
        limit = remaining[kind] if kind == "comment" else min(remaining[kind], available)
        if len(text) > limit:
            if pr not in over.setdefault(kind, []):
                over[kind].append(pr)
            text = row["text"] = text[:limit]
        remaining[kind] -= len(text)
        if kind == "description":
            available -= len(text)
        if text:
            yield row


def evidence(run):
    root = Path(run)
    writers = set((root / "writers").read_text().splitlines())
    with (root / "history.jsonl").open() as source:
        rows = list(map(json.loads, source))
    over = {}
    kept = list(bounded((row for row in rows if row.pop("user", None) in writers), over))
    (root / "evidence.json").write_text(json.dumps(kept, indent=1))   # one long line would be cut by an agent's tools
    unread = [row["pr"] for row in rows if row["kind"] == "unread"]
    for why, prs in [*((f"Over the {kind} limit, cut or left out", prs) for kind, prs in over.items()),
                     (f"Left out, more than {FILES} files", unread)]:
        if prs:
            print(f"{why}: " + ", ".join(f"PR {pr}" for pr in prs))


def safe(text):
    # isprintable excludes control and format codes but misses some invisible glyphs.
    return "".join(c if c.isprintable() and not re.match(
        "[\u034f\u115f\u1160\u17b4\u17b5\u180b-\u180f\u2800\u3164\ufe00-\ufe0f\uffa0\U000e0100-\U000e01ef]", c
    ) else " " for c in text)


def wording(line):
    return " ".join(re.sub(r"\s*\(from PR [0-9]+\)$", "", line.strip()).split())


def existing(repo, base):
    files = {name: rules.blob(repo, base, name) for name in ("rules.md", "REVIEW.md")}
    items = [line for _, data in files.values() for line in data.decode(errors="replace").splitlines()
             if re.match(r"^\s*-\s", line)]
    return files, items


def historical_lines(repo, commit):
    files, lines = existing(repo, commit)
    if any(len(data) > rules.LIMIT for _, data in files.values()):
        raise ValueError("historical rules file exceeds 8,000 bytes")
    return lines


def missing_lines(repo, commit, proposed):
    if not isinstance(commit, str) or not re.fullmatch(r"(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{64})", commit):
        raise ValueError("invalid rules merge commit")
    if subprocess.check_output(["git", "-C", repo, "cat-file", "-t", commit]) != b"commit\n":
        raise ValueError("expected a rules merge commit")
    if not proposed:
        return []
    after = historical_lines(repo, commit)
    before = historical_lines(repo, commit + "^1")
    accepted = set(map(wording, after))
    # Neither an old line nor a surviving sibling is a rewrite of a deleted proposal.
    known = set(map(wording, before + proposed))
    rewritten = {citation(line.strip()) for line in after if wording(line) not in known}
    return [line for line in proposed if wording(line) not in accepted and citation(line) not in rewritten]


def declines(repo, trusted):
    declined = {}
    for row in trusted[:20]:
        _, proposed = metadata(row)
        if row["merged_at"] is not None:
            proposed = missing_lines(repo, row["merge_commit_sha"], proposed)
        for line in proposed:
            declined.setdefault(wording(line), line)
    return list(declined.values())


def validation_inputs(run, repo, base):
    files, lines = existing(repo, base)
    declined = json.loads((Path(run) / "turned-down.json").read_bytes())
    return files, set(map(wording, lines + declined))


def capacity(repo, base):
    files, items = existing(repo, base)
    for name, (_, data) in files.items():
        if len(data) > rules.LIMIT:
            print(f"{name} already exceeds 8,000 bytes", file=sys.stderr)
            return 0
    return max(0, min(3, 20 - len(items)))


def answer(run, step, key):
    obj = json.loads((Path(run) / (step + ".json")).read_bytes())
    if not isinstance(obj, dict) or not isinstance(obj.get(key), list):
        raise ValueError(f"expected {key} array")
    return obj[key]


def problem(item, evidence):
    pr, kind, quote = (item.get(k) for k in ("pr", "kind", "quote"))
    if type(pr) is not int or kind not in ("comment", "description"):
        return "invalid PR number or source"
    if not isinstance(quote, str) or len(quote.strip()) < 20 or len(quote) > 300 or not any(
        e["pr"] == pr and e["kind"] == kind and quote in e["text"] for e in evidence
    ):
        return "quote must match 20–300 characters from one cited source"
    return invalid_line(item.get("rule"), pr)


def invalid_line(line, pr):
    if not isinstance(line, str) or len(line) > 300 or not line.startswith("- ") or not (
        line.endswith(f" (from PR {pr})") and wording(line) != "-"
    ):
        return "invalid rule length, bullet or PR attribution"
    if safe(line) != line or re.search(r"[<>\[\]]|://|\w@\S+\.\w|\b(?:https?:|mailto:|www\.)", line, re.I):
        return "link, markup or invisible character"


def append_rule(item, evidence, files, seen):
    name = item.get("file")
    if name not in tuple(files):
        return "unknown rules file"
    why = problem(item, evidence)
    if why:
        return why
    line = item["rule"]
    key = wording(line)
    if key in seen:
        return "duplicate rule"
    mode, data = files[name]
    if data and not data.endswith(b"\n"):
        data += b"\n"
    data += line.encode() + b"\n"
    if len(data) > rules.LIMIT:
        return f"{name} would exceed 8,000 bytes"
    files[name] = (mode or "100644", data)
    seen.add(key)


def clipped(reason):
    return reason if len(reason) <= 500 else reason[:494] + " [cut]"


def dropped(preview, number, item, why):
    rule = item.get("rule")
    wording = safe(rule)[:300] if isinstance(rule, str) else "no wording"
    pr = item.get("pr") if type(item.get("pr")) is int else "unknown"
    print(f"Rule {number} dropped: {why}\n  {wording}\n  Cites PR {pr}")
    preview["total"] += 1
    if len(preview["drops"]) < 10:
        preview["drops"].append(f"Rule {number} dropped: {clipped(why)}\n  {wording}")


def proposals(run, repo, base, limit):
    files, seen = validation_inputs(run, repo, base)
    evidence = json.loads((Path(run) / "evidence.json").read_bytes())
    accepted = []
    preview = dict(rules=[], drops=[], total=0)
    for number, obj in enumerate(answer(run, "propose", "rules"), 1):
        item = {k: obj.get(k) for k in ("file", "rule", "pr", "kind", "quote")} if isinstance(obj, dict) else {}
        why = "over quota" if number > int(limit) else append_rule(item, evidence, files, seen)
        if why:
            dropped(preview, number, item, why)
        else:
            accepted.append(dict(item, id=number))
    cited = {item["pr"] for item in accepted}
    context = dict(rules=accepted, evidence=[e for e in evidence if e["pr"] in cited])
    (Path(run) / "input.json").write_text(json.dumps(context, indent=1))
    (Path(run) / "drops.json").write_text(json.dumps(preview))
    return len(accepted)


def tracked(repo, base, path):
    if not isinstance(path, str) or not path or len(path) > 4096 or safe(path) != path:
        return False
    if any(p in ("", ".", "..") for p in path.split("/")):
        return False
    entry = subprocess.check_output(["git", "-C", repo, "--literal-pathspecs", "ls-tree", "-z", base, "--", path])
    return entry.startswith((b"100644 ", b"100755 ")) and entry.partition(b"\t")[2] == path.encode() + b"\0"


def challenge(item, decisions, repo, base):
    matches = [d for d in decisions if isinstance(d, dict) and type(d.get("id")) is int and d["id"] == item["id"]]
    if len(matches) != 1:
        return "missing or ambiguous decision"
    verdict = matches[0]
    action, reason = verdict.get("decision"), verdict.get("reason")
    if not isinstance(reason, str) or not safe(reason).strip() or action not in ("keep", "drop", "narrow"):
        return "invalid decision or reason"
    if action == "drop":
        return safe(reason)
    if item["kind"] == "description":
        fix, path = verdict.get("fix"), verdict.get("file")
        if not isinstance(fix, str) or not safe(fix).strip() or not tracked(repo, base, path):
            return "no fix identified in a tracked file"
        reason += f" ({path}: {fix})"
    if action == "narrow":
        item["rule"] = verdict.get("rule")
    item["challenge"] = action, safe(reason)


def patch(run, repo, base, files):
    # Use Git's native missing-newline markers and preserve executable modes.
    with tempfile.TemporaryDirectory(dir=run) as directory:
        env = dict(os.environ, GIT_INDEX_FILE=os.path.abspath(os.path.join(directory, "index")))

        def git(*args, data=None):
            return subprocess.check_output(["git", "-C", repo, *args], env=env, input=data)

        git("read-tree", base)
        for name, (mode, data) in files.items():
            if mode:
                oid = git("hash-object", "-w", "--stdin", data=data).strip().decode()
                git("update-index", "--add", "--cacheinfo", mode, oid, name)
        diff = git("diff", "--cached", "--binary", "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", base, "--", *files)
        (Path(run) / "tree").write_bytes(git("write-tree"))
        (Path(run) / "pending.patch").write_bytes(diff)


def finalize(run, repo, base):
    decisions = answer(run, "challenge", "decisions")
    context = json.loads((Path(run) / "input.json").read_bytes())
    files, seen = validation_inputs(run, repo, base)
    preview = json.loads((Path(run) / "drops.json").read_bytes())
    for item in context["rules"]:
        original, number = item["rule"], item["id"]
        why = challenge(item, decisions, repo, base) or append_rule(item, context["evidence"], files, seen)
        if why:
            dropped(preview, number, item, why)
            continue
        title = f"Rule {number} for {item['file']} from PR {item['pr']} ({item['kind']})"
        quote = safe(item["quote"])
        action, reason = item["challenge"]
        first = [f"Original: {original}"] if original != item["rule"] else []
        print(title, f"Quote: {quote}", *first, f"{action}: {reason}", item["rule"], sep="\n")
        text = "\n".join([title, item["rule"], *first, "Quote:", quote, action + ":", clipped(reason)])
        preview["rules"].append(dict(pr=item["pr"], rule=item["rule"], text=text))
    if preview["rules"]:
        patch(run, repo, base, files)
    (Path(run) / "preview.json").write_text(json.dumps(preview))
    return len(preview["rules"])
