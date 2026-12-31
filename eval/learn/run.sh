#!/usr/bin/env bash
# Manual only. One real challenger session, with the runner's sign-in and model spend.
#   TP_REVIEW_AGENT=codex eval/learn/run.sh
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=local/run.sh
. "$KIT/local/run.sh"

config_resolve ""
learn_agents
learn_start
repo="$run/fixture"
git init -q "$repo"
cat > "$repo/orders.py" <<'PY'
def visible_orders(orders, customer_id):
    """An empty result is valid when a customer has no orders yet."""
    return [o for o in orders if o.customer_id == customer_id]


def submit_order(items):
    if not items:
        raise ValueError("An order must contain at least one item")
    return tuple(items)
PY
echo '- Never expose orders belonging to another customer. (from PR 1)' > "$repo/rules.md"
git -C "$repo" add orders.py rules.md
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm 'Orders'
base="$(git -C "$repo" rev-parse HEAD)"

# Keep the answer key outside the challenge tree.
jq -n '{
  rules: [
    {id:1, pr:2, kind:"comment", file:"rules.md",
     rule:"- Raise an error when a customer has no orders. (from PR 2)",
     quote:"A new customer may have no orders. Return an empty list in that case."},
    {id:2, pr:3, kind:"comment", file:"rules.md",
     rule:"- Reject every empty collection in the application. (from PR 3)",
     quote:"Reject order submissions with no items before accepting payment."},
    {id:3, pr:4, kind:"comment", file:"rules.md",
     rule:"- Only return orders owned by the requesting customer. (from PR 4)",
     quote:"Filter these orders by customer ID to prevent cross-account disclosure."}
  ]
} | .evidence = [.rules[] | {pr, kind, text:.quote, time:"2026-01-01T00:00:00Z"}]' > "$run/input.json"
echo '{"rules":[],"drops":[],"total":0}' > "$run/drops.json"   # what the proposal step leaves

rebuild=0
learn_network
learn_session "$run" "$repo" "$base" challenge "$challenger" "$challenge_model" 3 2>"$run/challenge.err" ||
  die "challenge session failed or produced no safe answer"
say "Rule 1 contradicts the code. Rule 2 is too broad. Rule 3 is already covered."
learn_py finalize "$run" "$repo" "$base" 2>/dev/null || die "could not read the challenge or check its rules"
