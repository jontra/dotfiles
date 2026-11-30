#!/usr/bin/env bash
# Usage: podiums.sh <label>...
# One line per Podium: CPUs, load (1m/5m), CPU and memory pressure (PSI some avg60), memory
# available, disk free on /workspace, and the live Herdr agents on it. The coordinator places
# implementors from this.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 1 ] || die "usage: podiums.sh <herdr machine label>..."
printf '%-28s %4s %11s %7s %7s %9s %9s %6s\n' machine cpus load1/5 cpuPSI memPSI memAvail diskFree agents
for m in "$@"; do
  t="$(machine_target "$m")"
  read -r cpus l1 l5 cpsi mpsi mem disk < <(ssh -n -o ConnectTimeout=20 "$t" '
    l=$(cut -d" " -f1,2 /proc/loadavg)
    psi() { awk "/^some/ { split(\$3, a, \"=\"); print a[2] }" /proc/pressure/$1 2>/dev/null || echo -; }
    mem=$(awk "/MemAvailable/ { printf \"%.0fG\", \$2 / 1048576 }" /proc/meminfo)
    disk=$(df -BG --output=avail /workspace | tail -1 | tr -d " ")
    echo "$(nproc) $l $(psi cpu) $(psi memory) $mem $disk"' 2>/dev/null) ||
    { printf '%-28s unreachable\n' "$m"; continue; }
  agents="$(herdr --machine "$m" agent list 2>/dev/null |
    python3 -c 'import json,sys; print(len(json.load(sys.stdin)["result"]["agents"]))' 2>/dev/null || echo '?')"
  printf '%-28s %4s %11s %7s %7s %9s %9s %6s\n' "$m" "$cpus" "$l1/$l5" "$cpsi" "$mpsi" "$mem" "$disk" "$agents"
done
