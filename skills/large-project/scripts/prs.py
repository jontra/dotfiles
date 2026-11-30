#!/usr/bin/env python3
"""Usage: prs.py [project-dir] [--all] [--json]

The project's open PRs as one narrow Markdown table (it must fit a Herdr pane, or Claude Code
renders it as a list): PR link, plan entry and its stage, draft or ready, CI, human review, bot
review, Codex agreement, and the agent handling it, with a legend under it. Run
`sync.sh <project dir> pull` first so the implementors' files are current.

PRs are the GitHub PR links in impl/<agent>.md (the handling agent is the file's agent) and plan.md
(the agent is that P section's "Owner #N"). Review and CI state come from GitHub, read now; Codex
agreement from review/<agent>/pr-<n>/verdict-<sha>*.md matched against the PR's head. --all
includes merged and closed PRs; --json prints the detail behind each cell. Without a project dir:
the only project under docs/plans (one with a roster.md).
"""
import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

PR_URL = re.compile(r"https://github\.com/([\w.-]+)/([\w.-]+)/pull/(\d+)")
QUERY = """
query($owner: String!, $name: String!, $n: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $n) {
      number title url state isDraft headRefOid mergeable
      author { login }
      reviewRequests(first: 30) { nodes { requestedReviewer {
        __typename ... on User { login } ... on Team { name } ... on Bot { login } } } }
      reviews(last: 100) { nodes { state author { __typename login } } }
      reviewThreads(first: 100) { nodes { isResolved
        comments(first: 1) { nodes { author { __typename login } } } } }
      commits(last: 1) { nodes { commit { statusCheckRollup { state
        contexts(first: 100) { nodes {
          __typename
          ... on CheckRun { name status conclusion startedAt
            checkSuite { workflowRun { workflow { name } } } }
          ... on StatusContext { context state } } } } } } }
    }
  }
}"""
# Review state -> symbol, strongest first (a later comment does not undo an approval).
MARK = {"CHANGES_REQUESTED": "❌", "APPROVED": "✅", "COMMENTED": "💬", "REQUESTED": "⏳"}
RANK = {s: i for i, s in enumerate(MARK)}
BOT_NAMES = {"coderabbitai": "rabbit", "baz-reviewer": "baz", "baz-app": "baz",
             "copilot-pull-request-reviewer": "copilot"}
LEGEND = ("✅ approved/agrees · 💬 commented · ❌ changes requested/failed · ⏳ requested/running · "
          "N🧵 open threads · Codex ⚠ agreed on an older head")


def read(path):
    try:
        return open(path).read()
    except OSError:
        return ""


def roster(project):
    agents = {}
    for line in read(os.path.join(project, "roster.md")).splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) >= 4 and cells[0].isdigit():
            agents[int(cells[0])] = {"name": cells[1], "role": cells[2], "machine": cells[3]}
    return agents


def find_prs(project, agents):
    """{(owner, repo, n): {"agent", "plan", "what", "stage"}}"""
    prs = {}
    impl = os.path.join(project, "impl")
    for f in sorted(os.listdir(impl)) if os.path.isdir(impl) else []:
        agent = f[:-3] if f.endswith(".md") else f
        for line in read(os.path.join(impl, f)).splitlines():
            if re.match(r"\s*-\s*PR:", line):  # the implementor's own PRs: "- PR: [#n](…)"
                for m in PR_URL.finditer(line):
                    prs.setdefault(m.groups(), {})["agent"] = agent
    plan = read(os.path.join(project, "plan.md"))
    for section in re.split(r"(?m)^### ", plan)[1:]:
        head, _, body = section.partition("\n")
        label, _, what = head.partition(":")
        owner = re.search(r"Owner #(\d+)", body)
        stage = re.search(r"\bstage ([a-z][\w -]*?)(?:\s*[(.,;]|$)", body, re.M)
        # The section's own PR is the one after "PR "; other links are mentions.
        own = [m.groups() for m in re.finditer(r"\bPR \[[^\]]*\]\((" + PR_URL.pattern + r")\)", body)]
        for _, o, r, n in own:
            entry = prs.setdefault((o, r, n), {})
            entry.update(plan=label.strip(), what=what.strip(), stage=stage.group(1) if stage else "")
            if owner and "agent" not in entry:
                entry["agent"] = agents.get(int(owner.group(1)), {}).get("name", "")
    by_name = {a["name"]: n for n, a in agents.items()}
    for entry in prs.values():
        entry["number"] = by_name.get(entry.get("agent", ""))
    return prs


def fetch(key):
    owner, repo, n = key
    out = subprocess.run(
        ["gh", "api", "graphql", "-f", f"query={QUERY}", "-F", f"owner={owner}", "-F", f"name={repo}",
         "-F", f"n={n}"], capture_output=True, text=True)
    if out.returncode != 0:
        return key, {"error": out.stderr.strip()[:200]}
    return key, json.loads(out.stdout)["data"]["repository"]["pullRequest"]


def ci(pr):
    nodes = pr["commits"]["nodes"]
    rollup = nodes[0]["commit"]["statusCheckRollup"] if nodes else None
    if not rollup:
        return "—", []
    # A rerun adds a check run with the same name; only the latest of each counts (a cancelled
    # duplicate superseded by a pass is not a failure).
    latest = {}
    for c in rollup["contexts"]["nodes"]:
        if c["__typename"] == "CheckRun":
            wf = (((c.get("checkSuite") or {}).get("workflowRun") or {}).get("workflow") or {}).get("name")
            key = ("run", wf, c["name"])
        else:
            key = ("status", c["context"])
        if key not in latest or (c.get("startedAt") or "") >= (latest[key].get("startedAt") or ""):
            latest[key] = c
    failed, pending, total = [], 0, 0
    for c in latest.values():
        total += 1
        if c["__typename"] == "CheckRun":
            if c["status"] != "COMPLETED":
                pending += 1
            elif c["conclusion"] in ("FAILURE", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"):
                failed.append(c["name"])
        elif c["state"] in ("PENDING", "EXPECTED"):
            pending += 1
        elif c["state"] in ("FAILURE", "ERROR"):
            failed.append(c["context"])
    if failed:
        return f"❌ {len(failed)}", failed
    if pending:
        return f"⏳ {total - pending}/{total}", []
    return f"✅ {total}", []


def reviews(pr, bots):
    """{who: (state, open threads)} for humans or bots; the PR author's own replies are skipped."""
    author = (pr.get("author") or {}).get("login")
    state, threads = {}, {}

    def who_of(a):
        login = (a or {}).get("login")
        if not login or login == author or ((a.get("__typename") == "Bot") != bots):
            return None
        login = re.sub(r"\[bot\]$", "", login)
        return BOT_NAMES.get(login, login) if bots else login

    for r in pr["reviews"]["nodes"]:
        who = who_of(r.get("author"))
        if who and r["state"] in RANK and RANK[r["state"]] < RANK.get(state.get(who), 99):
            state[who] = r["state"]
    if not bots:
        for rr in pr["reviewRequests"]["nodes"]:
            r = rr.get("requestedReviewer") or {}
            who = r.get("login") or (f"@{r['name']}" if r.get("name") else None)
            if who and r.get("__typename") != "Bot":
                state.setdefault(who, "REQUESTED")
    for t in pr["reviewThreads"]["nodes"]:
        c = t["comments"]["nodes"]
        who = who_of(c[0].get("author")) if c else None
        if who and not t["isResolved"]:
            threads[who] = threads.get(who, 0) + 1
    return {w: (state.get(w), threads.get(w, 0)) for w in sorted(set(state) | set(threads))}


def short(text, width=32):
    text = re.sub(r"\s*\([^)]*\)", "", text).replace("`", "").strip()
    if len(text) <= width:
        return text
    return text[:width].rsplit(" ", 1)[0].rstrip(",;:") + "…"


def cell(rev):
    parts = [f"{w} {MARK.get(s, '')}{f' {k}🧵' if k else ''}".strip() for w, (s, k) in rev.items()]
    return " · ".join(parts) or "—"


def codex(project, agent, pr):
    if not agent:
        return "—"
    d = os.path.join(project, "review", agent, f"pr-{pr['number']}")
    if not os.path.isdir(d):
        return "—"
    # verdict-<sha, short or full>.md, written when Codex agrees with that head
    shas = [f[len("verdict-"):].split(".")[0] for f in os.listdir(d)
            if f.startswith("verdict-") and not f.endswith(".tmp")]
    if any(len(s) >= 7 and pr["headRefOid"].startswith(s) for s in shas):
        return "✅"
    if shas:
        return "⚠"
    return "💬" if os.path.exists(os.path.join(d, "codex-findings.md")) else "⏳"


def only_project():
    repo = os.environ.get("LP_REPO") or ("/workspace/act" if os.path.isdir("/workspace/act")
                                         else os.path.expanduser("~/dev/act"))
    plans = os.path.join(repo, "docs", "plans")
    found = sorted(os.path.join(plans, d) for d in os.listdir(plans) if os.path.isfile(
        os.path.join(plans, d, "roster.md"))) if os.path.isdir(plans) else []
    if len(found) != 1:
        sys.exit(f"{len(found)} projects under {plans}; name one: prs.py <project dir>\n" + "\n".join(found))
    return found[0]


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) > 1:
        sys.exit(__doc__)
    project = os.path.abspath(args[0]) if args else only_project()
    prs = find_prs(project, roster(project))
    if not prs:
        sys.exit("no PR links in impl/*.md or plan.md")
    with ThreadPoolExecutor(8) as pool:
        data = dict(pool.map(fetch, prs))
    rows, notes = [], []
    for key in sorted(prs, key=lambda k: (prs[k].get("plan") or "~", int(k[2]))):
        pr, meta = data[key], prs[key]
        owner, repo, n = key
        tag = "" if (owner, repo) == ("act-security", "act") else repo
        link = f"[{tag}#{n}](https://github.com/{owner}/{repo}/pull/{n})"
        agent = meta.get("agent") or ""
        row = {"pr": link, "plan": meta.get("plan", ""), "what": meta.get("what", ""),
               "stage": meta.get("stage", ""), "agent": f"#{meta['number']}" if meta.get("number") else agent or "?"}
        if "error" in pr:
            rows.append({**row, "state": "unreadable", "ci": "", "human": "", "bots": "", "codex": ""})
            notes.append(f"{link}: {pr['error']}")
            continue
        if pr["state"] != "OPEN" and "--all" not in sys.argv:
            continue
        # The plan's stage, with GitHub's facts it may not show yet.
        state = row["stage"] or ("open" if pr["state"] == "OPEN" else "")
        if pr["state"] != "OPEN":
            state = pr["state"].lower()
        elif pr["isDraft"]:
            state += " (draft)"
        if pr["state"] == "OPEN" and pr.get("mergeable") == "CONFLICTING":
            state += " ⚠conflict"
        ci_cell, failed = ci(pr)
        if failed:
            notes.append(f"{link} failing: " + ", ".join(failed))
        human, bots = reviews(pr, bots=False), reviews(pr, bots=True)
        rows.append({**row, "what": short(row["what"] or pr["title"]), "state": state, "ci": ci_cell,
                     "human": cell(human), "bots": cell(bots), "codex": codex(project, agent, pr),
                     "detail": {"title": pr["title"], "failed_checks": failed, "human": human, "bots": bots}})
    if "--json" in sys.argv:
        print(json.dumps(rows, indent=2, ensure_ascii=False))
        return
    cols = [("pr", "PR"), ("plan", "P"), ("what", "What"), ("state", "Stage"),
            ("ci", "CI"), ("human", "Humans"), ("bots", "Bots"), ("codex", "Codex"), ("agent", "Agent")]
    print("| " + " | ".join(h for _, h in cols) + " |")
    print("|" + "---|" * len(cols))
    for r in rows:
        print("| " + " | ".join(str(r.get(k, "")).replace("|", "\\|") for k, _ in cols) + " |")
    if not rows:
        print("\n(no open PRs)")
    print("\n" + LEGEND)
    for line in notes:
        print(f"\n{line}")


if __name__ == "__main__":
    main()
