#!/usr/bin/env python3
"""Verifier for the design-decision carve-out.

Fails loudly if any of the invariants the split depends on is broken, and
prints one PASS line per check so the result is auditable from the card:

  * all 185 findings are accounted for exactly once (batch + decisions)
  * no decision finding is still in the parallel batch
  * the parallel bundles still share no file with each other
  * bundles that share a file with a decision say so in `pending_decisions`
  * every decision names >= 2 options and every option states its trade-off
  * every evidence citation resolves to a real file and line range
  * decision-bundles.json / manifest.md / design-decisions.md are current

    python3 verify_bundles.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_decisions as sd  # noqa: E402

REPO = Path("/home/codebam/Documents/git/Viewport")
EXPECTED_LEGACY = [1, 12, 20, 33, 34, 39]


def cite_target(text: str) -> tuple[Path, int, int] | None:
    path, _, span = text.rpartition(":")
    if not path or not span:
        return None
    start, _, end = span.partition("-")
    try:
        first = int(start)
        last = int(end) if end else first
    except ValueError:
        return None
    return REPO / path, first, last


def main() -> int:
    failures: list[str] = []
    checks: list[str] = []

    findings = sd.load(sd.FINDINGS)
    bundles = sd.load(sd.BUNDLES)
    specs = sd.load(sd.SPECS)
    decisions = sd.build_decisions(specs, findings)

    # 1. nothing lost, nothing duplicated
    batch_findings = [f["title"] for b in bundles for f in b["findings"]]
    carved = [f["title"] for d in decisions for f in d["findings"]]
    accounted = batch_findings + carved
    if sorted(accounted) != sorted(f["title"] for f in findings):
        missing = sorted(set(f["title"] for f in findings) - set(accounted))
        dupes = sorted({t for t in accounted if accounted.count(t) > 1})
        failures.append(f"findings not accounted for exactly once: missing={missing} dupes={dupes}")
    else:
        checks.append(f"{len(findings)} findings accounted for exactly once: {len(batch_findings)} batch + {len(carved)} carved")

    # 2. no decision finding in the batch
    owners = sd.decision_titles(decisions)
    leaked = [t for t in batch_findings if t in owners]
    (failures if leaked else checks).append(
        f"no decision finding left in the batch ({len(owners)} carved titles)" if not leaked
        else f"decision findings still in the batch: {leaked}"
    )

    # 3. parallel bundles still file-disjoint
    seen: dict[str, int] = {}
    collisions = []
    for bundle in bundles:
        for path in bundle["files"]:
            if path in seen:
                collisions.append(f"{path} in #{seen[path]} and #{bundle['id']}")
            seen[path] = bundle["id"]
    (failures if collisions else checks).append(
        f"parallel bundles share 0 files ({len(seen)} files across {len(bundles)} bundles)" if not collisions
        else f"parallel bundles share files: {collisions[:5]}"
    )

    # 4. pending_decisions matches the real overlap
    wrong = []
    for bundle in bundles:
        expected = sorted(d["id"] for d in decisions if set(bundle["files"]) & set(d["files"]))
        if expected != sorted(bundle.get("pending_decisions", [])):
            wrong.append(f"#{bundle['id']}: {bundle.get('pending_decisions')} != {expected}")
    (failures if wrong else checks).append(
        "pending_decisions matches every file overlap with a decision" if not wrong
        else f"pending_decisions wrong: {wrong}"
    )

    # 5. every decision is a decision, not a one-line patch
    thin = []
    for decision in decisions:
        if len(decision["options"]) < 2:
            thin.append(f"D{decision['id']} has {len(decision['options'])} option(s)")
        for index, option in enumerate(decision["options"], 1):
            if not option.get("trade_off", "").strip() or not option.get("does", "").strip():
                thin.append(f"D{decision['id']} option {index} has no does/trade-off")
        for key in ("decision", "why_not_blind_fix", "recommendation", "acceptance"):
            if not decision.get(key, "").strip():
                thin.append(f"D{decision['id']} has no {key}")
        if decision["count"] != len(decision["findings"]):
            thin.append(f"D{decision['id']} count {decision['count']} != {len(decision['findings'])}")
    (failures if thin else checks).append(
        f"each of {len(decisions)} decisions names >= 2 options with a written trade-off" if not thin
        else f"decisions are underspecified: {thin}"
    )

    # 6. evidence citations resolve against the repo
    unresolved = []
    cited = 0
    for decision in decisions:
        for cite in decision["evidence"]:
            cited += 1
            target = cite_target(cite["ref"])
            if target is None:
                unresolved.append(f"D{decision['id']}: unparseable ref {cite['ref']!r}")
                continue
            path, first, last = target
            if not path.is_file():
                unresolved.append(f"D{decision['id']}: no such file {path}")
                continue
            lines = sum(1 for _ in path.open(encoding="utf-8", errors="ignore"))
            if first < 1 or last < first or last > lines:
                unresolved.append(f"D{decision['id']}: {cite['ref']} outside 1..{lines}")
    (failures if unresolved else checks).append(
        f"{cited} evidence citations resolve to a real file and line range under {REPO}" if not unresolved
        else f"unresolved evidence: {unresolved}"
    )

    # 7. the carved-out set is the one the review named
    legacy = sorted({b for d in decisions for b in d["legacy_bundles"]})
    (failures if legacy != EXPECTED_LEGACY else checks).append(
        f"decisions cover the review's legacy bundles {EXPECTED_LEGACY}" if legacy == EXPECTED_LEGACY
        else f"legacy bundles covered: {legacy}, expected {EXPECTED_LEGACY}"
    )

    # 8. generated files are current
    stale = sd.check(bundles, decisions)
    if sd.load(sd.DECISIONS) != decisions:
        stale.append("decision-bundles.json is stale")
    (failures if stale else checks).append(
        "bundles.json, decision-bundles.json, manifest.md and design-decisions.md are current"
        if not stale else f"generated files stale: {stale}"
    )

    for line in checks:
        print(f"PASS  {line}")
    for line in failures:
        print(f"FAIL  {line}", file=sys.stderr)
    print(f"{len(checks)} passed, {len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
