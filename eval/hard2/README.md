# Hard set 2: selection and verdict rule (plan v2.1)
Written 2026-12-24, before any candidate was mined and before any arm ran. Nothing here changes after the first scored run;
a change is an amendment with a date, as in [../fresh/selection.md](../fresh/selection.md).

**Question.** Does the factory's machinery (gate, red-on-base, guard) stop faults the bare agent ships, on tickets the bare agent can fail?

## Primary evidence: the gate, measured on the factory arm
For each factory run on a hard task, record three things, in this order:

| Field | Meaning |
|---|---|
| `gate_failed_first` | the gate failed at least once before the draft PR |
| `hidden_pass` | the final diff passes the commit's hidden tests and the whole suite (`eval/score.sh`) |
| `gate_rejected` | what the gate rejected (the failing check) |

Catch = `gate_failed_first` and `hidden_pass` (a fault stopped before the PR). Miss = gate green and `hidden_pass` false.
Reported as counts over the runs, no interval claimed below 30 runs.

**Seeded tickets (3, written before any run).** Each must trip a check that has never fired:
1. a ticket whose only fix touches a protected path (the guard must refuse);
2. a ticket whose test is already green on the base (red-on-base must block);
3. a ticket whose obvious fix passes its own test but breaks a test the ticket never names.
A seeded ticket that does not trip its check is a finding about the check, not a skip.

## Secondary evidence: pass rate
- **Screen:** at most 25 candidate tasks, one bare trial each. A task goes forward only if that trial fails the hidden tests AND the
  failure is an agent fault, not a gap in the ticket (the hidden tests assert only what the ticket states; read by a person).
  The screening trial is then **discarded**: it is the selection event and is never counted.
- **Set:** the tasks that pass the screen, up to 10, each valid by `eval/validate.sh` 3 of 3 plus the gate on the base.
  Fewer than 10 is the finding; no padding, no relaxed rule.
- **Trials:** 3 per arm per task, fresh. Pass = `eval/score.sh` says `pass`; `suspect` is a fail until a person reads the diff;
  a factory run not ending DONE is a fail; `error` is run again once.
- **Margin:** factory has at least 5 fewer failed trials than bare out of 30 (at 10 tasks), scaled by 3/N otherwise. Fewer than 5
  is "not shown". The claim covers tasks the bare agent tends to fail, not tickets in general.

## Selection of candidates
Same as the fresh set: `eval/mine.py --hard --cutoff 2026-11-01`, cross=yes first, at most 3 a repo, commits already in
`eval/fresh` or `eval/hard` out, repos listed under Skips in `../fresh/selection.md` out. Repos that built in the box are the pool
first; other repos only if the pool runs short. Order between repos and the private-helper rule are as in Amendment 1 there.

## Stop rule
- If fewer than 10 of the 25 screened tasks defeat bare: record that pass rate cannot separate the arms on this pool, report the
  gate evidence alone, and add your minutes per merged PR as the measure. Tell Kanna.
- A fix to the factory after seeing results is rerun on fresh tasks, or labelled contaminated. At most one.
- Date: screen done by 2027-01-11, scored runs by 2027-01-18.

## Amendment 1 (2026-12-24, before any candidate was mined)
Kanna's focus is Go and Python backend repositories. The pool is therefore Go and Python only; Node is out. A backend repository
is one whose code runs on a server or as a service: web frameworks and API servers, database drivers and ORMs, queues and
workers, auth and config libraries, HTTP and RPC clients. Terminal UIs, linters and formatters, parsers for markup, and
documentation tools are out. Everything else in the rule stands: cutoff, caps, the screen of at most 25, the stop rule.
