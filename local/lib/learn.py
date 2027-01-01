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

import checks
import rules

GENERAL = rules.TOPICS + "/general.md"   # where a rule goes that fits no topic file; people start the others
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
            yield sent[row["id"]], login, unix(row["body"]), row.get("commit_id") or ""
    for path in ("issues", "pulls"):
        for row in items(repo, f"{path}/{pr}/comments"):
            login = author(row, marker)
            if login:
                time = max(timestamp(row["created_at"]), sent.get(row.get("pull_request_review_id"), ""))
                yield time, login, unix(row["body"]), row.get("original_commit_id") or ""


def pull_records(repo, marker, merged, pr):
    detail = api(repo, f"pulls/{pr}")
    files = list(items(repo, f"pulls/{pr}/files"))
    if len(files) != number(detail["changed_files"]):
        if len(files) < FILES:
            raise ValueError("incomplete files")
        return [dict(pr=pr, kind="unread")]
    if any(rules.is_rules(f["filename"]) and (number(f["additions"]) or f.get("status") == "renamed")
           for f in files):
        return []
    rows = [dict(pr=pr, kind="comment", time=time, user=user, text=body, commit=commit)
            for time, user, body, commit in sorted(comments(repo, pr, marker), reverse=True)]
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
    found = re.findall(r"^<!-- ticket-to-pr learn: (\S+) (\S+)(?: removals=(.*))? -->\r?$", row["body"] or "", re.M)
    if not found:
        return created, [], []
    mark, payload, removals = found[-1]
    try:
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", mark) or timestamp(mark) > created:
            mark = created
    except ValueError:
        mark = created
    return mark, decode_proposals(payload), decode_proposals(removals, removal=True)


def removal_line(line):
    return (isinstance(line, str) and line.startswith("- ") and len(line) <= 1000
            and line.splitlines() == [line] and not re.search(r"[\x00\ud800-\udfff]", line))


def decode_proposals(payload, removal=False):
    # Two 1,000-character lines with JSON escapes, or three 300-character UTF-8 additions.
    if not payload or len(payload) > (16100 if removal else 4900):
        return []
    try:
        lines = json.loads(base64.b64decode(payload, validate=True).decode())
    except (ValueError, RecursionError):
        return []
    if not isinstance(lines, list) or len(lines) > (2 if removal else 3):
        return []
    if removal:
        return lines if all(map(removal_line, lines)) else []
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
    if (root / "check-open.json").exists():   # an open check PR: its evidence is read, and its lesson taken
        trusted.append(json.loads((root / "check-open.json").read_bytes()))
    trusted.sort(key=lambda row: (timestamp(row["created_at"]), row["number"]), reverse=True)
    declined, kept = declines(root / "base", trusted)
    (root / "turned-down.json").write_text(json.dumps(declined, indent=1))
    (root / "kept.json").write_text(json.dumps(kept, indent=1))
    latest = trusted[0] if trusted and not full else None
    cutoff = metadata(latest)[0] if latest else ""
    total_new = sum(p["merged_at"] > cutoff for p in merges)
    selected = newest(merges) if total_new else []
    new = {pr for merged, pr in selected if merged > cutoff}
    if not selected:
        since = f" since rules PR {latest['number']} (--full reads the last 300)" if latest else ""
        print(f"No PRs merged{since}", flush=True)
    elif latest:
        print(f"Reading {len(selected)} PRs, {len(new)} of them merged since rules PR {latest['number']}", flush=True)
    else:
        print(f"Reading {len(selected)} PRs merged", flush=True)
    if total_new > len(new):
        print(f"Left out {total_new - len(new)} older PRs", flush=True)
    (root / "mark").write_text(selected[0][0] if selected else "")
    return selected, new


def history(repo, marker, run, full):
    root = Path(run)
    pulls, new = select_history(root, full == "1")
    authors = set()
    with (root / "history.jsonl").open("w") as out:
        for record in records(repo, marker, pulls):
            if "user" in record:
                authors.add(record["user"])
            record["new"] = record["pr"] in new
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
    """{path: (mode, text)} of the lesson files, a mode of None for one that is not there, and their bullets."""
    files = {name: rules.blob(repo, base, name) for name in ("rules.md", *rules.topics(repo, base), "REVIEW.md")}
    if rules.has_room(repo, base):
        files.setdefault(GENERAL, (None, b""))
    return files, bullets(files)


def too_long(files):
    """Which limit of 8,000 bytes the files are over, or nothing: REVIEW.md has one, and the others share one."""
    if len(files["REVIEW.md"][1]) > rules.LIMIT:
        return "REVIEW.md"
    shared = [name for name, (mode, data) in files.items() if name != "REVIEW.md" and mode and data]
    if sum(len(files[name][1]) for name in shared) > rules.LIMIT:
        return shared[0] if len(shared) == 1 else "the rule files together"


def home(name, files):
    """The file a new rule goes to, or None. A repo with only a root rules.md keeps it until people move it,
    and one whose .agents is a link gets one."""
    there = [path for path, (mode, _) in files.items() if mode]
    root = "rules.md" in there and not any(p.startswith(rules.TOPICS) for p in there)
    default = "rules.md" if root or GENERAL not in files else GENERAL
    if name in ("rules.md", GENERAL):
        return default
    return name if name == "REVIEW.md" or name in there else None


def bullets(files):
    return [line for _, data in files.values() for line in data.decode(errors="replace").splitlines()
             if re.match(r"^\s*-\s", line)]


def historical_lines(repo, commit):
    files, lines = existing(repo, commit)
    if too_long(files):
        raise ValueError("historical rules files exceed 8,000 bytes")
    return lines


def merge_lines(repo, commit, needed):
    if not isinstance(commit, str) or not re.fullmatch(r"(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{64})", commit):
        raise ValueError("invalid rules merge commit")
    if subprocess.check_output(["git", "-C", repo, "cat-file", "-t", commit]) != b"commit\n":
        raise ValueError("expected a rules merge commit")
    if not needed:
        return [], []
    return historical_lines(repo, commit + "^1"), historical_lines(repo, commit)


def missing_lines(before, after, proposed):
    accepted = set(map(wording, after))
    # Neither an old line nor a surviving sibling is a rewrite of a deleted proposal.
    known = set(map(wording, before + proposed))
    rewritten = {citation(line.strip()) for line in after if wording(line) not in known}
    return [line for line in proposed if wording(line) not in accepted and citation(line) not in rewritten]


def declines(repo, trusted):
    declined, kept = {}, {}
    for row in trusted[:20]:
        _, proposed, removals = metadata(row)
        if row["merged_at"] is not None:
            before, after = merge_lines(repo, row["merge_commit_sha"], proposed or removals)
            proposed = missing_lines(before, after, proposed)
            proposed.extend(line for line in removals if line in before and line not in after)
            removals = [line for line in removals if line in after]
        for line in proposed:
            declined.setdefault(wording(line), line)
        kept.update(dict.fromkeys(removals))
    return list(declined.values()), list(kept)


def validation_inputs(run, repo, base):
    files, lines = existing(repo, base)
    declined = json.loads((Path(run) / "turned-down.json").read_bytes())
    return files, set(map(wording, lines + declined))


def capacity(repo, base):
    files, _ = existing(repo, base)
    over = too_long(files)
    if over:
        print(f"{over} already over 8,000 bytes", file=sys.stderr)
        return 0
    return 3


def unambiguous(pairs):
    """An object that names a key twice says two things, so it counts as empty."""
    obj = dict(pairs)
    return obj if len(obj) == len(pairs) else {}


def answer(run, step, *keys):
    obj = json.loads((Path(run) / (step + ".json")).read_bytes(), object_pairs_hook=unambiguous)
    if not isinstance(obj, dict) or not any(k in obj for k in keys) or not all(
        isinstance(obj.get(k, []), list) for k in keys
    ):
        raise ValueError(f"expected arrays for {keys}")
    return obj


def problem(item, evidence):
    pr, kind, quote = (item.get(k) for k in ("pr", "kind", "quote"))
    if type(pr) is not int or kind not in ("comment", "description"):
        return "invalid PR number or source"
    if not isinstance(quote, str) or len(quote.strip()) < 20 or len(quote) > 300 or not any(
        e["pr"] == pr and e["kind"] == kind and quote in e["text"] for e in evidence
    ):
        return "quote must match 20–300 characters from one cited source"


def addition(obj):
    if not isinstance(obj, dict):
        return {}
    sources = obj.get("sources")
    check = {"check": obj["check"]} if obj.get("check") else {}
    return dict(file=obj.get("file"), rule=obj.get("rule"), sources=[
        {k: row.get(k) for k in ("pr", "kind", "quote")} if isinstance(row, dict) else {}
        for row in sources
    ] if isinstance(sources, list) else [], **check)


def attributed(line, pr):
    if not isinstance(line, str) or len(line) > 1000:
        return None
    # A session may still write its own, such as "(from PR 3, PR 5, PR 9)." or two in a row.
    suffix = r"(?: +\(from PRs? *#?[0-9]+(?:(?:,| and|, and) *(?:PR )?#?[0-9]+)*\)\.?)+ *\Z"
    return re.sub(suffix, "", line, flags=re.IGNORECASE) + f" (from PR {pr})"


def invalid_line(line, pr):
    if not isinstance(line, str) or len(line) > 300 or not line.startswith("- ") or not (
        line.endswith(f" (from PR {pr})") and wording(line) != "-"
    ):
        return "invalid rule length, bullet or PR attribution"
    if safe(line) != line or re.search(r"[<>\[\]]|://|\w@\S+\.\w|\b(?:https?:|mailto:|www\.)", line, re.I):
        return "link, markup or invisible character"


def validate_rule(item, evidence, files, seen, authored=True):
    item["file"] = home(item.get("file"), files) if isinstance(item.get("file"), str) else None
    if item["file"] is None:
        return f"not a rules file that exists, nor {GENERAL}"
    sources = item["sources"]
    if not 2 <= len(sources) <= 5:
        return "expected 2 to 5 sources"
    for index, source in enumerate(sources, 1):
        why = problem(source, evidence)
        if why:
            return f"source {index}: {why}"
    prs = {source["pr"] for source in sources}
    if len(prs) < 2:
        return "expected at least two different PRs"
    # Host evidence remains in merge order, even when a comment was posted later.
    latest = next((row for row in evidence if row["pr"] in prs and row["new"]), None)
    if latest is None:
        return "must cite at least one new PR"
    if authored:
        item["rule"] = attributed(item["rule"], latest["pr"])
    why = invalid_line(item["rule"], latest["pr"])
    if why:
        return why
    if wording(item["rule"]) in seen:
        return "duplicate rule"


def append_rule(item, evidence, files, seen, write=True):
    why = validate_rule(item, evidence, files, seen, authored=item["challenge"][0] == "narrow")
    if why:
        return why
    if not write:
        seen.add(wording(item["rule"]))
        return None
    if len(bullets(files)) >= 20:
        return "no room within 20 rules"
    name, line = item["file"], item["rule"]
    mode, data = files[name]
    if data and not data.endswith(b"\n"):
        data += b"\n"
    data += line.encode() + b"\n"
    after = {**files, name: (mode or "100644", data)}
    if too_long(after):
        return f"{too_long(after)} would exceed 8,000 bytes"
    files[name] = after[name]
    seen.add(wording(line))


def clipped(reason):
    return reason if len(reason) <= 500 else reason[:494] + " [cut]"


def dropped(preview, number, item, why, removal=False, label="Rule"):
    rule = item.get("rule")
    wording = safe(rule)[:300] if isinstance(rule, str) else "no wording"
    label = "Removal" if removal else label
    citation = ""
    if not removal:
        prs = ", ".join(f"PR {s['pr']}" for s in item.get("sources", []) if type(s.get("pr")) is int)
        citation = f"\n  Cites {prs or 'PR unknown'}"
    print(f"{label} {number} dropped: {why}\n  {wording}{citation}")
    preview["total"] += 1
    if len(preview["drops"]) < 10:
        preview["drops"].append(f"{label} {number} dropped: {clipped(why)}\n  {wording}")


def line_index(files):
    # Keep byte offsets on the host. splitlines() would also treat Unicode separators as newlines.
    index = {}
    for name, (_, data) in files.items():
        rows = list(re.finditer(rb"[^\n]+(?:\n|$)|\n", data))
        lines = [re.sub(rb"\r?\n\Z", b"", row.group()).decode(errors="replace") for row in rows]
        for row, line, following in zip(rows, lines, lines[1:] + [""]):
            if line.startswith("- "):
                standalone = not following.strip() or following.startswith("- ") or bool(
                    re.match(r"^ {0,3}#{1,6}(?:\s|$)", following))
                index.setdefault(line, []).append((name, row.start(), row.end(), standalone))
    return index


def witness_problem(item, repo, base, index, targets):
    reason = item.get("reason")
    fields = {"check": "path", "gone": "name", "covered": "cover"}
    if not isinstance(reason, str) or reason not in fields:
        return "unknown removal reason"
    if set(item) != {"rule", "reason", fields[reason]}:
        return "expected exactly one matching witness"
    if reason == "check":
        found = tracked(repo, base, item["path"]) and not rules.is_rules(item["path"])
        return None if found else "check file is not tracked"
    if reason == "covered":
        cover = item["cover"]
        if not isinstance(cover, str) or cover not in index or cover in targets:
            return "expected another existing rule outside the removal targets"
        return None
    return name_problem(item["name"], item["rule"], repo, base)


def name_problem(name, rule, repo, base):
    # A whole name, without the sentence's punctuation: "liveName." or "veNam" would hide code that is still there.
    if not isinstance(name, str) or len(name) < 4 or not re.fullmatch(r"[\w.$@/-]*\w", name) or not re.search(
        rf"(?<!\w){re.escape(name)}(?!\w)", rule
    ):
        return "expected a whole name from the rule, with at least four characters and no whitespace"
    # Code never joins Order.validate, so each longer word of the name (of a path's last part) must be gone too.
    words = [name, *re.findall(r"\w{4,}", name.rpartition("/")[2])]
    paths = subprocess.check_output(["git", "-C", repo, "ls-tree", "-r", "-z", "--name-only", base]).split(b"\0")
    if any(word.encode() in path for word in words for path in paths if not rules.is_rules(os.fsdecode(path))):
        return "name still found in a file's path"
    result = subprocess.run(["git", "-C", repo, "grep", "-q", "-F", *(arg for word in words for arg in ("-e", word)), base,
                             "--", ":(top,exclude,literal)rules.md", ":(top,exclude,literal)REVIEW.md",
                             f":(top,exclude,glob){rules.TOPICS}/*.md"])
    if result.returncode != 1:
        return "name still found in the base" if result.returncode == 0 else "git grep failed"


def removal_problem(line, index, kept, seen):
    if not removal_line(line):
        return "expected a single bullet of at most 1,000 characters"
    if len(index.get(line, [])) != 1:
        return "rule must occur exactly once"
    if not index[line][0][3]:
        return "rule does not stand alone"
    if line in kept:
        return "previously kept by a reviewer"
    if line in seen:
        return "duplicate removal"
    seen.add(line)


def removals(run, repo, base, requested, files, preview):
    if not requested:
        return []
    index = line_index(files)
    kept = json.loads((Path(run) / "kept.json").read_bytes())
    targets = [obj.get("rule") for obj in requested[:2] if isinstance(obj, dict)]
    accepted, seen = [], set()
    for number, obj in enumerate(requested, 4):
        item = obj if isinstance(obj, dict) else {}
        line = item.get("rule")
        why = "over removal quota" if number > 5 else removal_problem(line, index, kept, seen)
        why = why or witness_problem(item, repo, base, index, targets)
        if why:
            dropped(preview, number, item, why, removal=True)
        else:
            accepted.append(dict(item, id=number, file=index[line][0][0]))
    return accepted


def check_problem(item, accepted, allowed):
    """Why the check that comes with a rule is not tested, or nothing. The rule stays either way."""
    if allowed != "1":
        return "not asked for"
    if any(other.get("check") for other in accepted):
        return "one check a run"
    return checks.code_problem(item["check"])


def proposals(run, repo, base, limit, allowed="0"):
    files, seen = validation_inputs(run, repo, base)
    evidence = json.loads((Path(run) / "evidence.json").read_bytes())
    accepted = []
    preview = dict(rules=[], removals=[], drops=[], total=0)
    request = answer(run, "propose", "rules", "removals")
    for number, obj in enumerate(request.get("rules", []), 1):
        item = addition(obj)
        why = "over quota" if number > int(limit) else validate_rule(item, evidence, files, seen)
        if why:
            dropped(preview, number, item, why)
        else:
            seen.add(wording(item["rule"]))
            if "check" in item and (why := check_problem(item, accepted, allowed)):
                dropped(preview, number, item, why, label="Check for rule")
                del item["check"]
            accepted.append(dict(item, id=number))
    cited = {source["pr"] for item in accepted for source in item["sources"]}
    checked = removals(run, repo, base, request.get("removals", []), files, preview)
    context = dict(rules=accepted, removals=checked, evidence=[e for e in evidence if e["pr"] in cited])
    (Path(run) / "input.json").write_text(json.dumps(context, indent=1))
    (Path(run) / "drops.json").write_text(json.dumps(preview))
    return len(accepted) + len(checked)


def tracked(repo, base, path):
    if not isinstance(path, str) or not path or len(path) > 4096 or safe(path) != path:
        return False
    if any(p in ("", ".", "..") for p in path.split("/")):
        return False
    entry = subprocess.check_output(["git", "-C", repo, "--literal-pathspecs", "ls-tree", "-z", base, "--", path])
    return entry.startswith((b"100644 ", b"100755 ")) and entry.partition(b"\t")[2] == path.encode() + b"\0"


def decision(number, decisions):
    if not all(isinstance(d, dict) and type(d.get("id")) is int for d in decisions):
        return {}   # an answer nobody can place may be the one against this
    matches = [d for d in decisions if d["id"] == number]
    return matches[0] if len(matches) == 1 else {}


def challenge(item, decisions, repo, base):
    verdict = decision(item["id"], decisions)
    if not verdict:
        return "missing or ambiguous decision"
    action, reason = verdict.get("decision"), verdict.get("reason")
    if not isinstance(reason, str) or not safe(reason).strip() or action not in ("keep", "drop", "narrow"):
        return "invalid decision or reason"
    if action == "drop":
        return safe(reason)
    if any(s["kind"] == "description" for s in item["sources"]):
        fix, path = verdict.get("fix"), verdict.get("file")
        if not isinstance(fix, str) or not safe(fix).strip() or not tracked(repo, base, path):
            return "no fix identified in a tracked file"
        reason += f" ({path}: {fix})"
    if action == "narrow":
        item["rule"] = verdict.get("rule")
    item["challenge"] = action, safe(reason)


def patch(run, repo, base, files, tree="tree", saved="pending.patch"):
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
        (Path(run) / tree).write_bytes(git("write-tree"))
        (Path(run) / saved).write_bytes(diff)


def confirmed_removals(context, decisions, files, preview):
    labels = {"check": "Tracked check", "gone": "Name absent from code", "covered": "Covered by"}
    index = line_index(files)
    edits = []
    for item in context.get("removals", []):
        number, line = item["id"], item["rule"]
        verdict = decision(number, decisions)
        action, reason = verdict.get("decision"), verdict.get("reason")
        if action != "remove" or not isinstance(reason, str) or not safe(reason).strip():
            why = "keep: " + safe(reason) if action == "keep" and isinstance(reason, str) else "no clear removal decision"
            dropped(preview, number, item, why, removal=True)
            continue
        name, start, end, _ = index[line][0]
        edits.append((name, start, end))
        witness = item.get("path") or item.get("name") or item.get("cover")
        text = f"Rule {number} from {name}\n{safe(line)}\n{labels[item['reason']]}: {safe(witness)}\nremove: {clipped(safe(reason))}"
        print(text)
        preview["removals"].append(dict(rule=line, text=text))
    for name, start, end in sorted(edits, reverse=True):
        mode, data = files[name]
        files[name] = mode, data[:start] + data[end:]


def check_kept(repo, base, item, verdict, preview):
    """Whether a rule becomes a check: the second session kept both, and check-repo.sh can take it. Otherwise it
    is a rule like the others."""
    if not item.get("check"):
        return False
    why = None if verdict.get("check") == "keep" else "the second session did not keep it"
    if why is None and not checks.parses(checks.whole(repo, base, item)):
        why = f"bash could not read {checks.PATH} with it"
    if why:
        dropped(preview, item["id"], item, why, label="Check for rule")
    return why is None


def finalize(run, repo, base, url=""):
    decisions = answer(run, "challenge", "decisions")["decisions"]
    context = json.loads((Path(run) / "input.json").read_bytes())
    files, seen = validation_inputs(run, repo, base)
    preview = json.loads((Path(run) / "drops.json").read_bytes())
    preview.setdefault("removals", [])
    confirmed_removals(context, decisions, files, preview)
    for item in context["rules"]:
        original, number = item["rule"], item["id"]
        why = challenge(item, decisions, repo, base)
        check = not why and check_kept(repo, base, item, decision(number, decisions), preview)
        why = why or append_rule(item, context["evidence"], files, seen, write=not check)
        if why:
            dropped(preview, number, item, why)
            continue
        title = f"Rule {number} as a check in {checks.PATH}" if check else f"Rule {number} for {item['file']}"
        action, reason = item["challenge"]
        first = [f"Original: {original}"] if original != item["rule"] else []
        quotes = []
        print(title)
        for source in item["sources"]:
            pr = source["pr"]
            label = f"PR {pr} ({source['kind']})"
            quote = safe(source["quote"])
            print(f"{label} {url}/pull/{pr}" if url else label, f"Quote: {quote}", sep="\n")
            quotes.extend([label + ":", quote])
        print(*first, f"{action}: {reason}", item["rule"], sep="\n")
        text = "\n".join([title, item["rule"], *first, *quotes, action + ":", clipped(reason)])
        if check:
            print(item["check"])
            checks.save(run, repo, base, item, text)
            continue
        preview["rules"].append(dict(prs=[s["pr"] for s in item["sources"]], rule=item["rule"], text=text))
    if preview["rules"] or preview["removals"]:
        patch(run, repo, base, files)
    (Path(run) / "preview.json").write_text(json.dumps(preview))
    return len(preview["rules"]) + len(preview["removals"])
