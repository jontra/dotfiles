#!/usr/bin/env python3
"""Usage: prs.py [project-dir] [--all] [--json]

The project's open PRs, one table row each: plan entry, draft or ready, CI, human review, AI review
(bots and the Codex reviewer), and the agent handling it. Run `sync.sh <project dir> pull` first so
the implementors' files are current.

PRs are the GitHub PR links in impl/<agent>.md (the handling agent is the file's agent) and plan.md
(the agent is that P section's "Owner #N"). State comes from GitHub, read now; Codex agreement from
review/<agent>/pr-<n>/verdict-<sha>*.md matched against the PR's head. --all includes merged and
closed PRs. Without a project dir: the only project under docs/plans (one with a roster.md).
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
      number title url state isDraft headRefOid mergeable reviewDecision
      author { login }
      reviewRequests(first: 30) { nodes { requestedReviewer {
        __typename ... on User { login } ... on Team { name } ... on Bot { login } } } }
      reviews(last: 100) { nodes { state author { __typename login } } }
      reviewThreads(first: 100) { nodes { isResolved
        comments(first: 1) { nodes { author { __typename login } } } } }
      commits(last: 1) { nodes { commit { statusCheckRollup { state
        contexts(first: 100) { nodes {
          __typename
          ... on CheckRun { name status conclusion }
          ... on StatusContext { context state } } } } } } }
    }
  }
}"""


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
    """{(owner, repo, n): {"agent": name, "plan": "P3"}}"""
    prs = {}
    by_name = {a["name"]: n for n, a in agents.items()}
    impl = os.path.join(project, "impl")
    for f in sorted(os.listdir(impl)) if os.path.isdir(impl) else []:
        agent = f[:-3] if f.endswith(".md") else f
        text = read(os.path.join(impl, f))
        # Prefer the PRs the implementor records as its own ("PR: [#n](…)"), then any it mentions.
        own = {m.groups() for line in text.splitlines() if re.match(r"\s*-\s*PR:", line)
               for m in PR_URL.finditer(line)}
        for key in own:
            prs.setdefault(key, {})["agent"] = agent
    plan = read(os.path.join(project, "plan.md"))
    for section in re.split(r"(?m)^### ", plan)[1:]:
        label = section.split(":", 1)[0].split()[0]
        owner = re.search(r"Owner #(\d+)", section)
        for m in PR_URL.finditer(section):
            entry = prs.setdefault(m.groups(), {})
            entry.setdefault("plan", label)
            if owner and "agent" not in entry:
                entry["agent"] = agents.get(int(owner.group(1)), {}).get("name", f"#{owner.group(1)}")
    for key, entry in prs.items():
        n = by_name.get(entry.get("agent", ""))
        entry["number"] = n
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
        return "no checks"
    failed, pending, total = [], 0, 0
    for c in rollup["contexts"]["nodes"]:
        total += 1
        if c["__typename"] == "CheckRun":
            if c["status"] != "COMPLETED":
                pending += 1
            elif c["conclusion"] in ("FAILURE", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"):
                failed.append(c["name"])
        else:
            if c["state"] in ("PENDING", "EXPECTED"):
                pending += 1
            elif c["state"] in ("FAILURE", "ERROR"):
                failed.append(c["context"])
    if failed:
        shown = ", ".join(failed[:3]) + (f" +{len(failed) - 3}" if len(failed) > 3 else "")
        return f"❌ {len(failed)} failed ({shown})"
    if pending:
        return f"⏳ {pending}/{total} running"
    return f"✅ {total} green"


def reviewers(pr, bots):
    """Latest state per reviewer, split into humans and bots; the PR author's own replies are skipped."""
    author = (pr.get("author") or {}).get("login")
    latest = {}
    for r in pr["reviews"]["nodes"]:
        a = r.get("author") or {}
        login = a.get("login")
        if not login or login == author or (a.get("__typename") == "Bot") != bots:
            continue
        # A comment after an approval or change request does not undo it.
        if r["state"] == "COMMENTED" and latest.get(login) in ("APPROVED", "CHANGES_REQUESTED"):
            continue
        if r["state"] in ("APPROVED", "CHANGES_REQUESTED", "COMMENTED", "DISMISSED"):
            latest[login] = r["state"]
    open_threads = {}
    for t in pr["reviewThreads"]["nodes"]:
        c = t["comments"]["nodes"]
        a = (c[0].get("author") or {}) if c else {}
        if t["isResolved"] or not a.get("login") or a.get("login") == author:
            continue
        if (a.get("__typename") == "Bot") == bots:
            open_threads[a["login"]] = open_threads.get(a["login"], 0) + 1
    return latest, open_threads


WORD = {"APPROVED": "approved", "CHANGES_REQUESTED": "changes requested", "COMMENTED": "commented",
        "DISMISSED": "dismissed"}


def human_status(pr):
    latest, threads = reviewers(pr, bots=False)
    parts = []
    for rr in pr["reviewRequests"]["nodes"]:
        r = rr.get("requestedReviewer") or {}
        if r.get("__typename") == "Bot":
            continue
        who = r.get("login") or (f"team {r['name']}" if r.get("name") else "?")
        if who not in latest:
            parts.append(f"{who}: requested")
    for who, state in latest.items():
        parts.append(f"{who}: {WORD[state]}" + (f", {threads.pop(who)} open" if who in threads else ""))
    parts += [f"{who}: {k} open" for who, k in threads.items()]
    return "; ".join(parts) or "none requested"


def codex_status(project, agent, pr):
    if not agent:
        return None
    d = os.path.join(project, "review", agent, f"pr-{pr['number']}")
    if not os.path.isdir(d):
        return "Codex: not started"
    # verdict-<sha, short or full>.md, written when Codex agrees with that head
    verdicts = [f[len("verdict-"):].split(".")[0] for f in os.listdir(d)
                if f.startswith("verdict-") and not f.endswith(".tmp")]
    if any(len(sha) >= 7 and pr["headRefOid"].startswith(sha) for sha in verdicts):
        return "Codex: agrees at head"
    if verdicts:
        return "Codex: agreed on an older head"
    if os.path.exists(os.path.join(d, "codex-findings.md")):
        return "Codex: discussing"
    return "Codex: reviewing"


def ai_status(project, agent, pr):
    latest, threads = reviewers(pr, bots=True)
    parts = []
    for who in sorted(set(latest) | set(threads)):
        short = re.sub(r"\[bot\]$", "", who)
        s = WORD.get(latest.get(who), "no review")
        parts.append(f"{short}: {s}" + (f", {threads[who]} open" if threads.get(who) else ""))
    codex = codex_status(project, agent, pr)
    if codex:
        parts.append(codex)
    return "; ".join(parts) or "none yet"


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
    agents = roster(project)
    prs = find_prs(project, agents)
    if not prs:
        sys.exit("no PR links in impl/*.md or plan.md")
    with ThreadPoolExecutor(8) as pool:
        data = dict(pool.map(fetch, prs))
    rows = []
    for key in sorted(prs, key=lambda k: int(k[2])):
        pr, meta = data[key], prs[key]
        owner, repo, n = key
        repo_tag = "" if (owner, repo) == ("act-security", "act") else f"{repo}"
        link = f"[{repo_tag}#{n}](https://github.com/{owner}/{repo}/pull/{n})"
        agent = meta.get("agent")
        who = f"#{meta['number']} {agent}" if meta.get("number") else (agent or "?")
        if "error" in pr:
            rows.append({"pr": link, "plan": meta.get("plan", ""), "title": "", "state": "unreadable",
                         "ci": pr["error"], "human": "", "ai": "", "agent": who})
            continue
        if pr["state"] != "OPEN" and "--all" not in sys.argv:
            continue
        state = pr["state"].lower() if pr["state"] != "OPEN" else ("draft" if pr["isDraft"] else "ready")
        if pr["state"] == "OPEN" and pr.get("mergeable") == "CONFLICTING":
            state += ", conflicts"
        rows.append({"pr": link, "plan": meta.get("plan", ""), "title": pr["title"], "state": state,
                     "ci": ci(pr), "human": human_status(pr), "ai": ai_status(project, agent, pr),
                     "agent": who})
    if "--json" in sys.argv:
        print(json.dumps(rows, indent=2))
        return
    cols = [("pr", "PR"), ("plan", "Plan"), ("title", "Title"), ("state", "State"), ("ci", "CI"),
            ("human", "Human review"), ("ai", "AI review"), ("agent", "Agent")]
    print("| " + " | ".join(h for _, h in cols) + " |")
    print("|" + "---|" * len(cols))
    for r in rows:
        print("| " + " | ".join(str(r[k]).replace("|", "\\|") for k, _ in cols) + " |")
    if not rows:
        print("\n(no open PRs)")


if __name__ == "__main__":
    main()
