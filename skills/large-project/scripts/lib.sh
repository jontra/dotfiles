# Shared helpers for the large-project scripts. Source it; do not run it.

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The machine running the leads ("home") is normally a Podium; a laptop checkout works too.
if [ -n "${LP_REPO:-}" ]; then HOME_REPO="$LP_REPO"
elif [ -d /workspace/act ]; then HOME_REPO=/workspace/act
else HOME_REPO="$HOME/dev/act"; fi
REMOTE_REPO=/workspace/act
# Where other Podiums keep this project's ledger mirror and their copy of this skill.
REMOTE_ROOT=lp
HOME_LABEL=lp-home

die() { echo "error: $*" >&2; exit 1; }

# Runs dx from the home checkout with mise active.
dx_run() { (cd "$HOME_REPO" && eval "$(mise activate bash)" >/dev/null 2>&1 && dx "$@"); }

# Podium env (dx ws --env) for new Podiums: the US gateway unless Yoni asks for Israel (LP_ENV=prod).
# A workspace that exists keeps its own env: look it up with ws_env, never assume one.
LP_ENV="${LP_ENV:-prod-us1}"

# canon_env <env>: us1 -> prod-us1; dev, prod and prod-us1 as they are.
canon_env() { case "$1" in us1) echo prod-us1 ;; dev|prod|prod-us1) echo "$1" ;; *) die "unknown Podium env '$1' (dev, prod, prod-us1/us1)" ;; esac; }
# env_host <env>: the env's gateway, which is also its Cloudflare Access app.
env_host() {
  case "$(canon_env "$1")" in
    dev) echo podium.int.actsecurity.dev ;; prod) echo podium.int.act.security ;; prod-us1) echo podium-us1.int.act.security ;;
  esac
}
# env_scope <env>: the middle label of the env's ssh alias podium.<scope>.<name>.
env_scope() { case "$(canon_env "$1")" in prod) echo prod-il ;; *) canon_env "$1" ;; esac; }

# ws_find <name>: "<full name> <env> <phase>" of the first workspace, in any env, named <name> or
# <login>-<name>; nothing when there is none.
ws_find() {
  dx_run ws list --all-envs -o json </dev/null 2>/dev/null | python3 -c '
import json, sys
ws = sys.argv[1]
for w in json.load(sys.stdin).get("items", []):
    if w["name"] == ws or w["name"].endswith("-" + ws):
        print(w["name"], w.get("env") or "prod", w.get("phase") or "-"); break' "$1"
}
# ws_env <name>: the env a workspace lives in (dies when there is no such workspace).
ws_env() {
  local f; f="$(ws_find "$1")"
  [ -n "$f" ] || die "no workspace $1 in any Podium env (dx ws ls --all-envs)"
  echo "$f" | awk '{ print $2 }'
}

# "<name> <env>" of the Podium workspace this script runs on (matched by pod IP), or empty off-Podium.
home_workspace() {
  [ -d /workspace/act ] || return 0
  dx_run ws list --all-envs -o json 2>/dev/null | python3 -c '
import json, socket, subprocess, sys
ips = set(subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split())
for w in json.load(sys.stdin).get("items", []):
    if w.get("podIP") in ips: print(w["name"], w.get("env") or "prod"); break'
}

# ws_alias <full name> [env]: the ssh alias dx wrote for a workspace (e.g.
# podium.prod-us1.yoni-londner-lp-auth-1); with an env, only that env's alias.
ws_alias() {
  local a scope='[a-z0-9-]+'
  [ -n "${2:-}" ] && scope="$(env_scope "$2")"
  a="$(grep -h -E "^Host podium\.$scope\.$1\$" ~/.ssh/config.d/*.conf ~/.ssh/config 2>/dev/null | awk '{ print $2; exit }')"
  [ -n "$a" ] || die "no ssh alias for workspace $1 (run: dx ws ssh $1${2:+ --env $2} -- true)"
  echo "$a"
}

# 2026-11-30-auth-rework -> auth-rework
project_slug() { basename "$1" | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}-//'; }

# ssh target of a saved Herdr machine, by label or id (herdr machine list: id, label, target, session, state).
machine_target() {
  local t
  t="$(herdr machine list </dev/null | awk -F'\t' -v m="$1" '$1 == m || $2 == m { print $3; exit }')"
  [ -n "$t" ] || die "no saved Herdr machine '$1' (herdr machine list)"
  echo "$t"
}

# Labels of every enabled saved machine, one per line.
enabled_machines() { herdr machine list | awk -F'\t' '$5 == "enabled" { print $2 }'; }

# reserve_agent_name <project dir> <short name>: prints "a<N>-<short name>" with the next free agent
# number N. N is one above the highest number in use anywhere: live Herdr agents (a<N>-…) and
# workspace labels (#<N> …) on this server and every enabled machine, the project's roster.md, and
# numbers reserved in the last 30 minutes by any launch on this machine (every launch runs on home). A lock serialises concurrent
# launches; the reservation holds N until the agent is live and in the roster. An unreachable
# machine is skipped with a warning.
reserve_agent_name() {
  local project_dir="$1" short="$2"
  [[ "$short" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "agent short name must be lowercase letters, digits and '-'"
  local state="${LP_STATE_DIR:-$HOME/.local/state/large-project}"
  mkdir -p "$state"
  local lock="$state/number.lock" tries=0
  until mkdir "$lock" 2>/dev/null; do
    tries=$((tries + 1))
    # A lock older than 5 minutes was left by a killed launch.
    if [ "$tries" -gt 300 ] || [ -n "$(find "$lock" -maxdepth 0 -mmin +5 2>/dev/null)" ]; then rm -rf "$lock"; fi
    sleep 1
  done
  local dir; dir="$(mktemp -d)"
  herdr agent list > "$dir/local.agents" 2>/dev/null || echo '{}' > "$dir/local.agents"
  herdr workspace list > "$dir/local.workspaces" 2>/dev/null || echo '{}' > "$dir/local.workspaces"
  local i=0 m
  while IFS= read -r m; do
    i=$((i + 1))
    if ! herdr --machine "$m" agent list </dev/null > "$dir/m$i.agents" 2>/dev/null; then
      echo "warning: machine '$m' unreachable; its agent numbers were not checked" >&2
      echo '{}' > "$dir/m$i.agents"
    fi
    herdr --machine "$m" workspace list </dev/null > "$dir/m$i.workspaces" 2>/dev/null || echo '{}' > "$dir/m$i.workspaces"
  done < <(enabled_machines)
  local n
  n="$(python3 - "$dir" "$project_dir/roster.md" "$state/reserved" <<'PY'
import glob, json, os, re, sys, time
nums = [0]
def walk(v, pattern):
    if isinstance(v, dict):
        for x in v.values(): walk(x, pattern)
    elif isinstance(v, list):
        for x in v: walk(x, pattern)
    elif isinstance(v, str):
        m = re.match(pattern, v)
        if m: nums.append(int(m.group(1)))
for f in glob.glob(sys.argv[1] + "/*.agents"):
    try: walk(json.load(open(f)), r"^a(\d+)-[a-z0-9_-]+$")
    except ValueError: pass
for f in glob.glob(sys.argv[1] + "/*.workspaces"):
    try: ws = json.load(open(f)).get("result", {}).get("workspaces", [])
    except ValueError: ws = []
    for w in ws:
        m = re.match(r"^#(\d+)\b", w.get("label") or "")
        if m: nums.append(int(m.group(1)))
if os.path.exists(sys.argv[2]):
    for line in open(sys.argv[2]):
        m = re.match(r"^\|\s*(\d+)\s*\|", line)
        if m: nums.append(int(m.group(1)))
if os.path.exists(sys.argv[3]):
    for line in open(sys.argv[3]):
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit() and time.time() - float(parts[1]) < 1800:
            nums.append(int(parts[0]))
print(max(nums) + 1)
PY
)"
  if ! [[ "$n" =~ ^[0-9]+$ ]]; then
    rm -rf "$dir" "$lock"
    die "could not work out the next agent number"
  fi
  local name="a$n-$short"
  if [ "${#name}" -gt 32 ]; then
    rm -rf "$dir" "$lock"
    die "agent name $name is longer than 32 characters; use a shorter name"
  fi
  echo "$n $(date +%s) $name" >> "$state/reserved"
  rm -rf "$dir" "$lock"
  echo "$name"
}

# a12-auth -> 12
agent_number() { local x="${1#a}"; echo "${x%%-*}"; }

# roster_add <project dir> <n> <agent> <role> <machine> <workspace> <worktree> <launched>
roster_add() {
  local roster="$1/roster.md"; shift
  [ -f "$roster" ] || printf '| # | agent | role | machine | workspace | worktree | launched |\n| --- | --- | --- | --- | --- | --- | --- |\n' > "$roster"
  printf '| %s | %s | %s | %s | %s | %s | %s |\n' "$@" >> "$roster"
}

# Machines (Herdr labels) that host at least one agent in the roster, excluding home.
roster_machines() {
  [ -f "$1/roster.md" ] || return 0
  awk -F'|' 'NR > 2 { gsub(/^ +| +$/, "", $5); if ($5 != "home" && $5 != "") print $5 }' "$1/roster.md" | sort -u
}
