#!/usr/bin/env bash
# Usage: sync.sh <project-dir> push|pull [--machine <label>]
#        sync.sh <project-dir> watch [--interval <seconds>] [--max-wait <seconds>]
# Keeps the home ledger and each other Podium's mirror (~/lp/<slug>) in step. Every file has one writer:
#   push: home-written files (everything but impl/ and review/) -> each machine's mirror, and this
#   skill -> the machine's ~/lp/.skill (remote agents read their role files there).
#   pull: impl/ and review/ (written by implementors and their Codex reviewers on the Podium) -> home.
#   watch: push and pull every <interval> (default 60s); exits with one JSON line when a pulled file
#   changed ({"event":"changed","files":[...]}) or after <max-wait> (default 3600s, {"event":"idle"}).
#   Run it as a background command; its exit is the coordinator's doorbell.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 2 ] || die "usage: sync.sh <project-dir> push|pull|watch [options]"
PROJECT_DIR="$(cd "$1" && pwd)"; MODE="$2"; shift 2
ONLY=""; INTERVAL=60; MAX_WAIT=3600
while [ $# -gt 0 ]; do
  case "$1" in
    --machine) ONLY="${2:?}"; shift 2 ;;
    --interval) INTERVAL="${2:?}"; shift 2 ;;
    --max-wait) MAX_WAIT="${2:?}"; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
SLUG="$(project_slug "$PROJECT_DIR")"

machines() { if [ -n "$ONLY" ]; then echo "$ONLY"; else roster_machines "$PROJECT_DIR"; fi; }

RSYNC=(rsync -a --timeout=30 -e "ssh -o ConnectTimeout=20")

push() {
  local m t
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    t="$(machine_target "$m" 2>/dev/null)" || { echo "warning: skipping $m (not a saved Herdr machine)" >&2; continue; }
    ssh -n -o ConnectTimeout=20 "$t" "mkdir -p ~/$REMOTE_ROOT/$SLUG/impl ~/$REMOTE_ROOT/$SLUG/review ~/$REMOTE_ROOT/.skill" ||
      { echo "warning: push to $m failed" >&2; continue; }
    "${RSYNC[@]}" --exclude /impl/ --exclude /review/ "$PROJECT_DIR/" "$t:$REMOTE_ROOT/$SLUG/" </dev/null ||
      echo "warning: push to $m failed" >&2
    "${RSYNC[@]}" -L --delete "$SKILL_DIR/" "$t:$REMOTE_ROOT/.skill/" </dev/null ||
      echo "warning: skill push to $m failed" >&2
  done < <(machines)
}

pull() {
  local m t
  mkdir -p "$PROJECT_DIR/impl" "$PROJECT_DIR/review"
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    t="$(machine_target "$m" 2>/dev/null)" || { echo "warning: skipping $m (not a saved Herdr machine)" >&2; continue; }
    "${RSYNC[@]}" "$t:$REMOTE_ROOT/$SLUG/impl/" "$PROJECT_DIR/impl/" </dev/null 2>/dev/null || echo "warning: pull impl/ from $m failed" >&2
    "${RSYNC[@]}" "$t:$REMOTE_ROOT/$SLUG/review/" "$PROJECT_DIR/review/" </dev/null 2>/dev/null || echo "warning: pull review/ from $m failed" >&2
  done < <(machines)
}

# Fingerprint of the pulled files, one "<md5> <path>" line each.
fingerprint() {
  python3 - "$PROJECT_DIR" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
for top in ("impl", "review"):
    for d, _, files in sorted(os.walk(os.path.join(root, top))):
        for f in sorted(files):
            if f.endswith(".tmp"): continue
            p = os.path.join(d, f)
            print(hashlib.md5(open(p, "rb").read()).hexdigest(), os.path.relpath(p, root))
PY
}

case "$MODE" in
  push) push ;;
  pull) pull ;;
  watch)
    START=$(date +%s)
    BEFORE="$(fingerprint)"
    while :; do
      push 2>/dev/null; pull
      AFTER="$(fingerprint)"
      if [ "$AFTER" != "$BEFORE" ]; then
        python3 - "$BEFORE" "$AFTER" <<'PY'
import json, sys
def parse(s): return dict(reversed(l.split(" ", 1)) for l in s.splitlines() if " " in l)
b, a = parse(sys.argv[1]), parse(sys.argv[2])
print(json.dumps({"event": "changed", "files": sorted(p for p in a if b.get(p) != a[p])}))
PY
        exit 0
      fi
      if [ $(( $(date +%s) - START )) -ge "$MAX_WAIT" ]; then echo '{"event":"idle"}'; exit 0; fi
      sleep "$INTERVAL"
    done
    ;;
  *) die "mode must be push, pull or watch" ;;
esac
