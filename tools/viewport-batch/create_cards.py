#!/usr/bin/env python3
"""Create the Viewport card batch from bundles.json.

Run ON the host whose board is the batch runner:
    python3 create_cards.py              # one parallel card per bundle
    python3 create_cards.py --decisions  # the six design-decision cards
    python3 create_cards.py --dry-run    # print the plan, create nothing

Design-decision findings live in decision-bundles.json and are never in
bundles.json (split_decisions.py enforces that). This script refuses to run if
one leaked back into the batch, because a worker cannot choose the operator's
trade-off — and it creates the decision side as *blocked* cards that state the
decision and its options instead of a patch instruction.
"""

import argparse
import json
import subprocess
import sys

HERMES = "hermes"
BOARD = "viewport"
REPO = "/home/codebam/Documents/git/Viewport"
MODEL, PROVIDER = "meta/muse-ember-1.1:free", "openrouter"
HERE = __import__("os").path.dirname(__import__("os").path.abspath(__file__))
BUNDLES = __import__("os").path.join(HERE, "bundles.json")
DECISIONS = __import__("os").path.join(HERE, "decision-bundles.json")


def die(message):
    print(f"refusing: {message}", file=sys.stderr)
    raise SystemExit(1)


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def batch_guard(bundles, decisions):
    """A decision finding in the batch would become a blind parallel patch."""
    owned = {title for decision in decisions for title in decision["titles"]}
    leaked = [(bundle["id"], finding["title"]) for bundle in bundles for finding in bundle["findings"] if finding["title"] in owned]
    if leaked:
        die(
            "decision findings are still in the parallel batch — run `python3 split_decisions.py` first: "
            + "; ".join(f"#{bundle} {title}" for bundle, title in leaked)
        )


def chunk(bundle, cap):
    """Split one bundle's findings into sequential parts of at most `cap`.

    Disjointness (union-find) is what stops parallel worktrees colliding, and it
    is also what makes some bundles large: one umbrella finding naming files
    from several areas drags every finding on those files into one component.
    Splitting such a bundle into parallel bundles would give the files back to
    two worktrees at once, so the parts are chained with --parent instead: same
    component, one card at a time, each within one worker turn.
    """
    findings = bundle["findings"]
    if cap <= 0 or len(findings) <= cap:
        return [bundle]
    parts = -(-len(findings) // cap)
    size = -(-len(findings) // parts)
    chunks = [findings[i : i + size] for i in range(0, len(findings), size)]
    out = []
    for index, chunk in enumerate(chunks, 1):
        part = dict(bundle)
        part["findings"] = chunk
        part["count"] = len(chunk)
        part["files"] = sorted({path for finding in chunk for path in (finding.get("paths") or [finding["file"]])})
        part["part"] = (index, len(chunks))
        out.append(part)
    return out


def body_for_bundle(bundle):
    part = bundle.get("part")
    parts = [
        f"Fix bundle #{bundle['id']} — {bundle['severity']} — from the round-12 full-repo analysis."
        + (f" Part {part[0]}/{part[1]} of the same component." if part else ""),
        "",
        f"{bundle['count']} finding(s) in {len(bundle['files'])} file(s):",
        "",
    ]
    for path in bundle["files"]:
        parts.append(f"- `{path}`")
    if part:
        parts += [
            "",
            f"Part {part[0]} of {part[1]}: this component is too large for one worker turn, so it is",
            "one card per part, each depending on the previous. Never run two parts in parallel —",
            "they share the component's files. Start after the previous part is done.",
        ]
    if bundle.get("pending_decisions"):
        parts += [
            "",
            f"**Pending design decision(s): {', '.join(f'D{i}' for i in bundle['pending_decisions'])}** —",
            "those files are owned by a card blocked on the operator. Do not change the behaviour",
            "of the feature that decision covers; fix only what this bundle names, and say in a",
            "comment if a fix here would presuppose the decision.",
        ]
    parts += ["", "## Findings", ""]
    for index, finding in enumerate(bundle["findings"], 1):
        parts += [
            f"### {index}. {finding['title']}",
            f"- severity: **{finding['severity']}**",
            f"- locations: `{finding['files']}`",
            f"- why: {finding['why']}",
            "",
        ]
    parts += RULES
    return "\n".join(parts)


def body_for_decision(decision):
    parts = [
        f"## Decision needed — D{decision['id']} — carved out of the parallel fix batch",
        "",
        f"Legacy bundle(s): {', '.join(f'#{i}' for i in decision['legacy_bundles'])} · "
        f"{decision['count']} finding(s) · {len(decision['files'])} file(s):",
        "",
    ]
    for path in decision["files"]:
        parts.append(f"- `{path}`")
    parts += [
        "",
        f"**Decision:** {decision['decision']}",
        "",
        "**Why this is not a worker's call:**",
        "",
        decision["why_not_blind_fix"],
        "",
        "**Evidence:**",
        "",
    ]
    for cite in decision["evidence"]:
        parts.append(f"- `{cite['ref']}` — {cite['note']}")
    parts += ["", "**Options:**", ""]
    for index, option in enumerate(decision["options"], 1):
        parts += [
            f"{index}. **{option['name']}**",
            f"   - does: {option['does']}",
            f"   - trade-off: {option['trade_off']}",
        ]
    parts += [
        "",
        f"**Recommendation:** {decision['recommendation']}",
        "",
        f"**Acceptance for whichever option is chosen:** {decision['acceptance']}",
        "",
        "**Findings in this decision (kept out of the batch):**",
        "",
    ]
    for index, finding in enumerate(decision["findings"], 1):
        parts += [
            f"{index}. **{finding['title']}** — `{finding['files']}`",
            f"   - why: {finding['why']}",
        ]
    parts += [
        "",
        "## Rules",
        "- This card is **blocked on the operator**: answer with the option number in a comment",
        "  before any code changes. A patch that silently picks a side is the failure this card",
        "  exists to prevent.",
        "- Once an option is chosen, the acceptance line above is the gate, not the bundle's.",
        "- Work in THIS card's worktree; never touch another worktree.",
        "- Build in this worktree's own `target/` (cargo's default). Never point",
        "  `CARGO_TARGET_DIR` at the main checkout or another worktree; never `cargo",
        "  clean` the main target, never touch source mtimes.",
        "- Narrow gate only, covering what you changed: `cargo test -p <crate> <module>`",
        "  and/or `node tests/<suite>.test.js <module>`. No whole-suite sweeps,",
        "  no `clippy --all-targets`.",
        "- Commit with `git commit --no-verify`. Add the trailer",
        "  `Assisted-by: DeepSeek V4.1 Flash` as the last paragraph.",
        "- Do NOT push `main`. Push only your own branch:",
        "  `git push -u origin HEAD` (branch is already `wt/<task-id>`).",
    ]
    return "\n".join(parts)


RULES = [
    "## Rules",
    "- Work in THIS card's worktree; never touch another worktree.",
    "- Build in this worktree's own `target/` (cargo's default). Never point",
    "  `CARGO_TARGET_DIR` at the main checkout or another worktree; never `cargo",
    "  clean` the main target, never touch source mtimes.",
    "- Narrow gate only, covering what you changed: `cargo test -p <crate> <module>`",
    "  and/or `node tests/<suite>.test.js <module>`. No whole-suite sweeps,",
    "  no `clippy --all-targets`.",
    "- Commit with `git commit --no-verify`. Add the trailer",
    "  `Assisted-by: DeepSeek V4.1 Flash` as the last paragraph.",
    "- Do NOT push `main`. Push only your own branch:",
    "  `git push -u origin HEAD` (branch is already `wt/<task-id>`).",
    "- If a finding turns out to be wrong, say so in a comment and change nothing",
    "  for it; do not invent a fix to look productive.",
]


def create(title, body, blocked, dry_run, parents=None, show_body=False):
    cmd = [
        HERMES, "kanban", "--board", BOARD, "create", title,
        "--assignee", "fixer", "--model", MODEL, "--provider", PROVIDER,
        "--workspace", f"worktree:{REPO}", "--body-file", "-", "--json",
    ]
    for parent in parents or []:
        cmd += ["--parent", parent]
    if blocked:
        cmd += ["--initial-status", "blocked"]
    if dry_run:
        suffix = f"  (after {', '.join(parents)})" if parents else ""
        print(f"=== {'blocked' if blocked else 'parallel'}: {title}{suffix}")
        if show_body:
            print(body)
        return None
    completed = subprocess.run(cmd, input=body, text=True, capture_output=True)
    if completed.returncode != 0:
        print(f"FAIL {title}: {completed.stderr.strip()[:300]}", file=sys.stderr)
        return None
    try:
        return json.loads(completed.stdout).get("id")
    except Exception:
        return completed.stdout.strip().split()[-1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--decisions", action="store_true", help="create the design-decision cards (blocked)")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--show-body", action="store_true", help="with --dry-run, print the full bodies")
    parser.add_argument("--chunk", type=int, default=6, help="max findings per card; larger components are chained in order (0 = off)")
    parser.add_argument("--bundles", default=BUNDLES)
    parser.add_argument("--decisions-file", default=DECISIONS)
    args = parser.parse_args()

    bundles = load(args.bundles)
    decisions = load(args.decisions_file)
    batch_guard(bundles, decisions)

    created = []
    if args.decisions:
        for decision in decisions:
            title = f"Decide D{decision['id']}: {decision['decision'][:80]}"
            task_id = create(title, body_for_decision(decision), True, args.dry_run, show_body=args.show_body)
            created.append((f"D{decision['id']}", task_id))
            print(f"{'planned' if args.dry_run else 'created'} D{decision['id']:>2} -> {task_id}")
    else:
        cards = [(bundle, part) for bundle in bundles for part in chunk(bundle, args.chunk)]
        print(f"batch: {len(bundles)} bundles -> {len(cards)} cards, max {max(c['count'] for _, c in cards)} findings each")
        previous: dict[int, str] = {}
        for bundle, part in cards:
            parents = [previous[bundle["id"]]] if bundle["id"] in previous and previous[bundle["id"]] else []
            label = f" part {part['part'][0]}/{part['part'][1]}" if part.get("part") else ""
            title = (f"Fix #{bundle['id']} ({bundle['severity']}, {bundle['count']}f){label}: "
                     f"{part['findings'][0]['title'][:70]}")
            task_id = create(title, body_for_bundle(part), False, args.dry_run, parents=parents, show_body=args.show_body)
            if bundle["id"] in previous or part.get("part"):
                previous[bundle["id"]] = task_id or f"part-{part['part'][0] - 1}"
            created.append((bundle["id"], task_id))
            print(f"{'planned' if args.dry_run else 'created'} #{bundle['id']:>2}{label} -> {task_id}")
    print(f"\n{len(created)} {'planned' if args.dry_run else 'created'} on board '{BOARD}'")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
