#!/usr/bin/env python3
"""Cluster review findings into fix bundles that share no file.

The first generator keyed every bundle on the *primary* file of its findings,
so bundles stayed internally consistent while sharing dozens of secondary
files with each other: two workers were handed branches that both edited
`crates/viewport/src/apply/output.rs` and only met at merge time. The
invariant we actually need is stronger and must hold over *every* file a
finding names, not just the first one:

    no file appears in two bundles

Reaching it is a connected-components problem. Two findings conflict when
they touch at least one common file, so the findings form a graph; a bundle is
one connected component, and components are disjoint by construction. That is
exactly what a union-find over the normalised file sets computes.

Because a big component is a consequence of the constraint, not a bug in the
clustering, each bundle also lists its findings in `sections` (slice + primary
file) so a worker can still work file-by-file and commit as it goes.

Usage:
  bundle-findings.py findings.json -o bundles.json -m manifest.md
  bundle-findings.py findings.json -o bundles.json -m manifest.md --check
  bundle-findings.py --selftest

`findings.json` is the durable corpus; `bundles.json` and `manifest.md` are
generated. The input may also be an older bundles.json, which is how a corpus
is produced from one: `--emit-findings findings.json`. The old bundle ids are
carried through as `supersedes` so an existing board can be mapped onto the
new numbering.
"""

from __future__ import annotations

import argparse
import collections
import json
import os
import re
import sys
import tempfile

SEVERITY_ORDER = {"high": 0, "medium": 1, "low": 2}

# A path component may not contain whitespace, ':', ',' or a glob char, so any
# token that still has a line reference ("foo.rs:12-34") or prose in it fails
# loudly instead of silently becoming a bundle key of its own.
PATH_RE = re.compile(r"^[A-Za-z0-9_.@+~-]+(?:/[A-Za-z0-9_.@+~-]+)*$")
LINE_RE = re.compile(r":\d+(?:-\d+)?$")


class Finding:
    """One review finding with its file set reduced to plain paths."""

    def __init__(self, record: dict, index: int) -> None:
        self.record = dict(record)
        self.index = index
        self.slice = self.record.get("slice", "")
        self.title = self.record["title"]
        self.severity = self.record.get("severity", "low")
        self.why = self.record.get("why", "")
        self.raw_files = self.record["files"]
        self.paths = normalize_paths(self.raw_files)
        # `file` is the primary file. It carried a line range in at least one
        # record ("packaging/Containerfile:18-22"), which is a location, not a
        # path, and must not become part of a bundle's file list.
        self.primary = normalize_paths(self.record.get("file", ""))[0] or self.paths[0]
        # Bundle numbering from whatever produced the input, so a board built
        # from the previous bundles.json can be mapped onto the new one.
        self.old_bundles: list[int] = []
        if self.primary not in self.paths:
            raise SystemExit(
                f"finding {index} ({self.title!r}): primary file {self.primary!r} "
                f"is not among its own files {self.paths}"
            )

    @property
    def dedupe_key(self) -> tuple[str, ...]:
        return (self.slice, self.title, self.raw_files, self.severity, self.why)


def normalize_paths(blob: str) -> list[str]:
    """Split a `files` field into plain, deduplicated paths, order preserved."""
    out: list[str] = []
    for token in blob.split(","):
        token = token.strip()
        if not token:
            continue
        path = LINE_RE.sub("", token)
        if not PATH_RE.match(path):
            raise SystemExit(f"malformed file reference: {token!r} (path {path!r})")
        if path not in out:
            out.append(path)
    if not out:
        raise SystemExit(f"file reference has no paths: {blob!r}")
    return out


def load_findings(path: str) -> list[Finding]:
    """Flatten the input into findings; remember which old bundle held each."""
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, list):
        raise SystemExit(f"{path}: expected a JSON list")

    findings: list[Finding] = []
    for entry in data:
        if "findings" in entry:  # a bundle
            old_id = entry.get("id")
            for record in entry["findings"]:
                finding = Finding(record, len(findings))
                if isinstance(old_id, int):
                    finding.old_bundles.append(old_id)
                findings.append(finding)
        else:  # a bare finding
            finding = Finding(entry, len(findings))
            old_id = entry.get("old_bundle")
            if isinstance(old_id, int):
                finding.old_bundles.append(old_id)
            findings.append(finding)
    if not findings:
        raise SystemExit(f"{path}: no findings found")
    return findings


class UnionFind:
    def __init__(self, size: int) -> None:
        self.parent = list(range(size))

    def find(self, item: int) -> int:
        root = item
        while self.parent[root] != root:
            root = self.parent[root]
        while self.parent[item] != root:  # path compression
            self.parent[item], item = root, self.parent[item]
        return root

    def union(self, left: int, right: int) -> None:
        left_root, right_root = self.find(left), self.find(right)
        if left_root != right_root:
            # Keep the smaller index as the root so component order — and with
            # it the numbering — is stable across runs.
            if left_root < right_root:
                self.parent[right_root] = left_root
            else:
                self.parent[left_root] = right_root


def cluster(findings: list[Finding], skip: int | None = None) -> list[list[int]]:
    """Connected components of findings that share any file (union-find)."""
    uf = UnionFind(len(findings))
    owner: dict[str, int] = {}
    for finding in findings:
        if finding.index == skip:
            continue
        for path in finding.paths:
            if path in owner:
                uf.union(owner[path], finding.index)
            else:
                owner[path] = finding.index
    groups: dict[int, list[int]] = collections.defaultdict(list)
    for finding in findings:
        groups[uf.find(finding.index)].append(finding.index)
    return list(groups.values())


def glue_findings(findings: list[Finding]) -> list[Finding]:
    """Findings that on their own join files nothing else connects.

    A finding is glue when dropping it splits its bundle: with that finding
    out of the graph, its own files fall into two or more components. These
    are the umbrella "everything is untested / every shell is wrong" findings,
    which is why one bundle can cover several crates. They stay in one bundle
    — disjointness is the invariant — but naming them points at what a human
    would split to get smaller cards.
    """
    glue = []
    for finding in findings:
        if len(finding.paths) < 2:
            continue
        components = cluster(findings, skip=finding.index)
        component_of: dict[str, int] = {}
        for group_id, members in enumerate(components):
            for index in members:
                if index == finding.index:
                    # The finding is out of the graph; its own paths must not
                    # be attributed to the singleton component it forms there.
                    continue
                for path in findings[index].paths:
                    component_of[path] = group_id
        if len({component_of[p] for p in finding.paths if p in component_of}) > 1:
            glue.append(finding)
    return glue


def build_bundles(findings: list[Finding]) -> list[dict]:
    bundles = []
    for members in cluster(findings):
        ordered = sorted(
            members,
            key=lambda i: (
                findings[i].slice,
                findings[i].primary,
                SEVERITY_ORDER.get(findings[i].severity, 9),
                i,
            ),
        )
        severities = {findings[i].severity for i in ordered}
        severity = min(severities, key=lambda s: SEVERITY_ORDER.get(s, 9))
        files = sorted({p for i in ordered for p in findings[i].paths})
        slices = collections.Counter(findings[i].slice for i in ordered)

        # Work order for the card body: one section per slice + primary file.
        sections: list[dict] = []
        for position, index in enumerate(ordered, start=1):
            finding = findings[index]
            key = (finding.slice, finding.primary)
            if not sections or sections[-1]["_key"] != key:
                sections.append(
                    {
                        "_key": key,
                        "slice": finding.slice,
                        "file": finding.primary,
                        "findings": [],
                    }
                )
            sections[-1]["findings"].append(position)
        for section in sections:
            del section["_key"]

        records = []
        for index in ordered:
            record = dict(findings[index].record)
            record["file"] = findings[index].primary
            record["paths"] = findings[index].paths
            records.append(record)

        bundles.append(
            {
                "slice": slices.most_common(1)[0][0],
                "slices": sorted(slices),
                "severity": severity,
                "count": len(ordered),
                "files": files,
                "supersedes": sorted({b for i in ordered for b in findings[i].old_bundles}),
                "sections": sections,
                "findings": records,
            }
        )

    def order(bundle: dict) -> tuple[int, int, str]:
        return (
            SEVERITY_ORDER.get(str(bundle["severity"]), 9),
            -int(bundle["count"]),
            str(bundle["files"][0]),
        )

    bundles.sort(key=order)
    for number, bundle in enumerate(bundles, start=1):
        bundle["id"] = number
    # `id` first keeps the JSON readable and the old consumers happy.
    return [
        {"id": b["id"], **{k: v for k, v in b.items() if k != "id"}} for b in bundles
    ]


def collisions(bundles: list[dict]) -> dict[str, list[int]]:
    """Files referenced by more than one bundle — the invariant this fixes."""
    seen: dict[str, list[int]] = collections.defaultdict(list)
    for bundle in bundles:
        for path in bundle["files"]:
            seen[path].append(bundle["id"])
    return {path: ids for path, ids in seen.items() if len(ids) > 1}


def selftest() -> int:
    """Guard the two properties this tool exists for, without a fixture dir."""
    failures: list[str] = []

    def check(name: str, condition: bool) -> None:
        print(f"  {'ok  ' if condition else 'FAIL'} {name}")
        if not condition:
            failures.append(name)

    check(
        "line references are stripped from paths",
        normalize_paths("a.rs:1-2, b/c.rs:3, d/e.rs") == ["a.rs", "b/c.rs", "d/e.rs"],
    )
    check(
        "duplicate paths collapse",
        normalize_paths("a.rs:1, a.rs:2") == ["a.rs"],
    )
    for junk in ("junk path", "a.rs -> b.rs", ""):
        try:
            normalize_paths(junk)
        except SystemExit:
            rejected = True
        else:
            rejected = False
        check(f"malformed reference rejected: {junk!r}", rejected)

    def finding(title: str, files: str, primary: str, index: int) -> Finding:
        return Finding(
            {
                "slice": "s",
                "title": title,
                "files": files,
                "severity": "high",
                "why": "why",
                "file": primary,
            },
            index,
        )

    # The bug: two findings whose *primary* files differ but whose secondary
    # files overlap used to land in different bundles.
    left = finding("left", "src/a.rs:1, src/shared.rs:2", "src/a.rs", 0)
    right = finding("right", "src/b.rs:3, src/shared.rs:4", "src/b.rs", 1)
    ap = finding("ap", "src/a.rs:9", "src/a.rs", 2)
    bundles = build_bundles([left, right, ap])
    check("findings sharing a secondary file are one bundle", len(bundles) == 1)
    check(
        "the bundle lists every referenced file",
        bundles[0]["files"] == ["src/a.rs", "src/b.rs", "src/shared.rs"],
    )
    check("no finding is lost", sum(b["count"] for b in bundles) == 3)

    # Disjoint findings must stay apart, or the merge above is meaningless.
    only_a = finding("only-a", "src/c.rs:1", "src/c.rs", 0)
    only_b = finding("only-b", "src/d.rs:2", "src/d.rs", 1)
    check("disjoint findings are not merged", len(build_bundles([only_a, only_b])) == 2)

    # The detector itself, on a hand-made (wrong) document.
    broken = [{"id": 1, "files": ["x.rs"]}, {"id": 2, "files": ["x.rs", "y.rs"]}]
    check("shared file is detected", collisions(broken) == {"x.rs": [1, 2]})
    check("disjoint document reports no collision", collisions(bundles) == {})

    if failures:
        print(f"selftest FAILED ({len(failures)})", file=sys.stderr)
        return 1
    print("selftest OK")
    return 0


def render_manifest(
    bundles: list[dict], findings: list[Finding], glue: list[Finding]
) -> str:
    shared_total = len(
        {
            path
            for bundle in bundles
            for path in bundle["files"]
            if sum(path in other["files"] for other in bundles) > 1
        }
    )
    lines = [
        "# Viewport round-12 fix bundles",
        "",
        f"{len(findings)} findings -> {len(bundles)} bundles; **{shared_total} files "
        "shared between bundles**.",
        "",
        "Clustered by union-find over *every* file a finding references. The first",
        "pass keyed each bundle on the primary file only and left 38 files in two",
        "or more bundles, so parallel worktrees collided on merge. Disjointness",
        "now holds by construction: a bundle is one connected component of",
        "findings that share any file.",
        "",
        "Large bundles are the price of that guarantee, not an artefact: one",
        "umbrella finding naming files from several areas drags every finding on",
        "those files into the same component. Findings are listed in work order",
        "(slice, then primary file) for that reason. The forced merges are named",
        "below so they can be split at the finding level if a bundle is too big",
        "for one worker turn.",
        "",
        "Generated by `scripts/bundle-findings.py` from `findings.json`; regenerate",
        "rather than editing. `--check` fails if this file is stale.",
        "",
        "| id | severity | slices | findings | files |",
        "| --- | --- | --- | --- | --- |",
    ]
    for bundle in bundles:
        lines.append(
            f"| {bundle['id']} | {bundle['severity']} | "
            f"{', '.join(bundle['slices'])} | {bundle['count']} | "
            f"{len(bundle['files'])} |"
        )
    lines.append("")

    if glue:
        lines += [
            "## Forced merges (glue findings)",
            "",
            "Dropping any one of these from `findings.json` splits its bundle. They",
            "are the umbrella findings that make the big bundles big; splitting one",
            "into per-file findings is what would make those bundles smaller.",
            "",
        ]
        for finding in sorted(glue, key=lambda f: (-len(f.paths), f.title)):
            lines.append(
                f"- **{finding.title}** — {len(finding.paths)} file(s): "
                f"{', '.join(f'`{p}`' for p in finding.paths)}"
            )
        lines.append("")

    for bundle in bundles:
        lines.append(
            f"## #{bundle['id']} · {bundle['severity']} · "
            f"{', '.join(bundle['slices'])} · {bundle['count']} finding(s) · "
            f"{len(bundle['files'])} file(s)"
        )
        if bundle["supersedes"]:
            lines.append(
                f"_supersedes old bundle(s): "
                f"{', '.join(f'#{n}' for n in bundle['supersedes'])}_"
            )
        for path in bundle["files"]:
            lines.append(f"- `{path}`")
        for position, record in enumerate(bundle["findings"], start=1):
            why = record["why"].replace("\n", " ")
            if len(why) > 200:
                why = why[:197].rstrip() + "..."
            lines.append(
                f"  - **{position}. {record['title']}** — {record['files']} — {why}"
            )
        lines.append("")

    return "\n".join(lines)


def write_atomic(path: str, text: str) -> None:
    directory = os.path.dirname(os.path.abspath(path))
    os.makedirs(directory, exist_ok=True)
    handle, temp = tempfile.mkstemp(dir=directory, prefix=".tmp-", text=True)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(temp, path)
    except BaseException:
        os.unlink(temp)
        raise


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "input", nargs="?", help="findings.json (or an older bundles.json)"
    )
    parser.add_argument("-o", "--out", default="bundles.json")
    parser.add_argument("-m", "--manifest", default="manifest.md")
    parser.add_argument(
        "--repo",
        help="Viewport checkout: warn about referenced files that do not exist",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="regenerate in memory and fail unless the files on disk match",
    )
    parser.add_argument(
        "--selftest",
        action="store_true",
        help="check the clustering and collision detector on built-in cases",
    )
    parser.add_argument(
        "--emit-findings",
        metavar="PATH",
        help="also write the flattened finding corpus (the durable input to "
        "this tool; bundles.json is generated output, not a source)",
    )
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()
    if not args.input:
        parser.error("an input file is required unless --selftest is given")

    findings = load_findings(args.input)

    unique: list[Finding] = []
    seen_keys: set[tuple[str, ...]] = set()
    duplicate_count = 0
    for finding in findings:
        if finding.dedupe_key in seen_keys:
            duplicate_count += 1
            continue
        seen_keys.add(finding.dedupe_key)
        unique.append(finding)
    del findings
    findings = []
    for index, finding in enumerate(unique):
        kept = Finding(finding.record, index)
        kept.old_bundles = finding.old_bundles
        findings.append(kept)

    bundles = build_bundles(findings)
    shared = collisions(bundles)
    placed = [record["files"] for bundle in bundles for record in bundle["findings"]]

    print(f"findings in: {len(findings)} (exact duplicates dropped: {duplicate_count})")
    print(f"bundles out: {len(bundles)}")
    sizes = sorted((int(b["count"]) for b in bundles), reverse=True)
    print(
        f"sizes: largest {sizes[0]}, median {sizes[len(sizes) // 2]}, total {sum(sizes)}"
    )
    print(f"  top five: {sizes[:5]}")
    buckets: collections.Counter[int] = collections.Counter(
        1 if n == 1 else 2 if n <= 3 else 5 if n <= 9 else 10 if n <= 19 else 20
        for n in sizes
    )
    print(
        "  bundles by size: "
        + ", ".join(
            f"{label} finding(s): {buckets[key]}"
            for key, label in ((1, "1"), (2, "2-3"), (5, "4-9"), (10, "10-19"), (20, "20+"))
        )
    )
    print(f"cross-bundle file collisions: {len(shared)}")
    for path, ids in sorted(shared.items()):
        print(f"  COLLISION {path} -> bundles {ids}")

    if args.repo:
        missing = [
            path
            for bundle in bundles
            for path in bundle["files"]
            if not os.path.exists(os.path.join(args.repo, path))
        ]
        print(f"referenced files missing from {args.repo}: {len(missing)}")
        for path in missing:
            print(f"  MISSING {path}")

    glue = glue_findings(findings)
    print(f"glue findings (dropping one splits its bundle): {len(glue)}")
    for finding in sorted(glue, key=lambda f: (-len(f.paths), f.title)):
        print(f"  {finding.title[:88]} ({len(finding.paths)} files)")

    if shared:
        print("error: bundles still share files", file=sys.stderr)
        return 1
    if len(placed) != len(findings):
        print(
            f"error: {len(placed)} findings placed, {len(findings)} in input",
            file=sys.stderr,
        )
        return 1

    document = json.dumps(bundles, indent=1, ensure_ascii=False) + "\n"
    manifest = render_manifest(bundles, findings, glue) + "\n"

    if args.emit_findings and not args.check:
        corpus = []
        for finding in sorted(
            findings, key=lambda f: (f.slice, f.title, f.primary, f.index)
        ):
            record = dict(finding.record)
            record["slice"] = finding.slice
            record["file"] = finding.primary
            record["paths"] = finding.paths
            record.pop("old_bundle", None)
            if finding.old_bundles:
                record["old_bundle"] = finding.old_bundles[0]
            corpus.append(record)
        write_atomic(
            args.emit_findings,
            json.dumps(corpus, indent=1, ensure_ascii=False) + "\n",
        )
        print(f"wrote {args.emit_findings} ({len(corpus)} findings)")

    if args.check:
        problems = 0
        for path, expected in ((args.out, document), (args.manifest, manifest)):
            try:
                with open(path, encoding="utf-8") as fh:
                    actual = fh.read()
            except FileNotFoundError:
                print(f"{path}: MISSING", file=sys.stderr)
                problems += 1
                continue
            if actual == expected:
                print(f"{path}: OK ({len(bundles)} bundles, 0 collisions)")
            else:
                print(f"{path}: STALE - regenerate with the same arguments", file=sys.stderr)
                problems += 1
        return 1 if problems else 0

    write_atomic(args.out, document)
    write_atomic(args.manifest, manifest)
    print(f"wrote {args.out} and {args.manifest}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
