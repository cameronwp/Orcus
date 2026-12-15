"""Diff two bills of packages and write the result as Markdown.

A bill has one "<name> <version>" line per component (see the clean up section of
build_files/build.sh). RPM versions are EVRs and compared with rpm's rules; git commit
SHAs can't be ordered, so they are reported as "changed".
"""

import argparse
import re
from pathlib import Path

SHA_RE = re.compile(r"^[0-9a-f]{40}$")
SEGMENT_RE = re.compile(r"~|\^|[0-9]+|[A-Za-z]+")


class MyArgs(argparse.Namespace):
    """CLI arguments"""

    old: str
    new: str
    output: str
    old_label: str


def arg_parser():
    """Define the parser"""
    parser = argparse.ArgumentParser(description="Diff two bills of packages as Markdown")

    parser.add_argument("--old", type=str, required=True, help="bill of the previous build")
    parser.add_argument("--new", type=str, required=True, help="bill of this build")
    parser.add_argument("--output", type=str, required=True, help="Markdown file to write")
    parser.add_argument(
        "--old-label", type=str, default="the previous build", help="what --old came from, e.g. a run URL"
    )

    return parser


def read_bill(path: Path) -> dict[str, str]:
    """name -> version; a name listed more than once (e.g. gpg-pubkey) gets its versions joined"""
    versions: dict[str, list[str]] = {}
    for line in path.read_text().splitlines():
        if not line.strip():
            continue
        name, _, version = line.partition(" ")
        versions.setdefault(name, []).append(version.strip())
    return {name: ", ".join(sorted(v)) for name, v in versions.items()}


def rpmvercmp(a: str, b: str) -> int:
    """rpm's version segment comparison, including ~ (sorts first) and ^ (sorts after the end)"""
    if a == b:
        return 0
    sa, sb = SEGMENT_RE.findall(a), SEGMENT_RE.findall(b)
    i = 0
    while True:
        x = sa[i] if i < len(sa) else None
        y = sb[i] if i < len(sb) else None
        if x == "~" or y == "~":
            if x != "~":
                return 1
            if y != "~":
                return -1
        elif x == "^" or y == "^":
            if x is None:
                return -1
            if y is None:
                return 1
            if x != "^":
                return 1
            if y != "^":
                return -1
        elif x is None and y is None:
            return 0
        elif x is None:
            return -1
        elif y is None:
            return 1
        elif x.isdigit() != y.isdigit():
            return 1 if x.isdigit() else -1
        elif x.isdigit():
            if int(x) != int(y):
                return 1 if int(x) > int(y) else -1
        elif x != y:
            return 1 if x > y else -1
        i += 1


def split_evr(evr: str) -> tuple[int, str, str]:
    epoch = 0
    match = re.match(r"^(\d+):(.*)$", evr)
    if match:
        epoch, evr = int(match.group(1)), match.group(2)
    version, _, release = evr.rpartition("-") if "-" in evr else (evr, "", "")
    return epoch, version, release


def compare(old: str, new: str) -> int | None:
    """1 upgrade, -1 downgrade, None if the versions can't be ordered"""
    if SHA_RE.match(old) or SHA_RE.match(new) or "," in old or "," in new:
        return None
    (oe, ov, orel), (ne, nv, nrel) = split_evr(old), split_evr(new)
    if oe != ne:
        return 1 if ne > oe else -1
    return rpmvercmp(nv, ov) or rpmvercmp(nrel, orel) or None


def table(rows: list[tuple[str, ...]], headers: tuple[str, ...]) -> str:
    lines = ["| " + " | ".join(headers) + " |", "|" + "---|" * len(headers)]
    lines += ["| " + " | ".join(f"`{cell}`" for cell in row) + " |" for row in rows]
    return "\n".join(lines)


def section(title: str, rows: list[tuple[str, ...]], headers: tuple[str, ...], collapsed: bool) -> str:
    body = table(rows, headers)
    if collapsed:
        return f"<details><summary><b>{title} ({len(rows)})</b></summary>\n\n{body}\n\n</details>"
    return f"### {title} ({len(rows)})\n\n{body}"


def main(args: type[MyArgs]):
    """Business logic"""
    old_path, new_path = Path(args.old), Path(args.new)
    for path in (old_path, new_path):
        if not path.is_file():
            return f"bill of packages not found: {path}"

    old, new = read_bill(old_path), read_bill(new_path)

    added = [(n, new[n]) for n in sorted(new.keys() - old.keys())]
    removed = [(n, old[n]) for n in sorted(old.keys() - new.keys())]
    upgraded, downgraded, changed = [], [], []
    for name in sorted(old.keys() & new.keys()):
        if old[name] == new[name]:
            continue
        row = (name, old[name], new[name])
        {1: upgraded, -1: downgraded, None: changed}[compare(old[name], new[name])].append(row)

    out = [
        "## Package changes",
        "",
        f"Compared with {args.old_label}.",
        "",
        f"{len(downgraded)} downgraded, {len(upgraded)} upgraded, {len(added)} added, "
        f"{len(removed)} removed, {len(changed)} changed.",
    ]
    change_headers = ("Package", "Old", "New")
    if downgraded:
        out += ["", section("⚠️ Downgraded", downgraded, change_headers, collapsed=False)]
    if added:
        out += ["", section("Added", added, ("Package", "Version"), collapsed=False)]
    if removed:
        out += ["", section("Removed", removed, ("Package", "Version"), collapsed=False)]
    if changed:
        out += ["", section("Changed (commit or unordered)", changed, change_headers, collapsed=False)]
    if upgraded:
        out += ["", section("Upgraded", upgraded, change_headers, collapsed=True)]

    Path(args.output).write_text("\n".join(out) + "\n")

    if downgraded:
        # GitHub Actions annotation, shown on the run page
        print(f"::warning title=Package downgrades::{len(downgraded)} packages downgraded since {args.old_label}")
    print(f"wrote {args.output}")
    return None


if __name__ == "__main__":
    parser = arg_parser()
    args: type[MyArgs] = parser.parse_args(namespace=MyArgs)
    err = main(args)
    if err is not None:
        parser.error(err)
