#!/usr/bin/env python3
"""Generate `share/scripts/manifest.json` — the embedded script set's index.

Run from the repository root:

    python3 tools/gen_scripts_manifest.py            # rewrite the manifest
    python3 tools/gen_scripts_manifest.py --check    # exit 1 if it is stale

D19 (`docs/decisions.md`) makes `kwik` the owner of the book pipeline: the 26
`.py` and the 23 `.lua` templates live in `share/scripts/`, are embedded in the
binary, and are materialised into a temporary directory to run. That only works
if the binary can (a) enumerate the set and (b) prove each file is the one it
shipped, because the set imports itself and half a copy would fail in ways that
look like a bug in the book.

So the manifest carries, per file:

    file          path relative to share/scripts/
    kind          "script" (run with python) or "template" (materialised, never run)
    sha256        digest of the bytes as committed
    requires      imported third-party distributions, derived from the AST
    min_python    the interpreter floor for that file

`requires` is derived, not declared by hand: `requirements.txt` used to be one
list for the whole folder, which is how a script could silently use a package
nobody had installed. An import that maps to no known distribution is an error
here rather than a traceback at run time.

The source of truth for the bytes is this repository. `kwik5-project-template`
ships no `Scripts/` at all, so there is nothing to copy from and nothing to
drift.
"""

from __future__ import annotations

import argparse
import ast
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SET_DIR = ROOT / "share" / "scripts"
MANIFEST = SET_DIR / "manifest.json"

#: Import name -> the distribution that provides it. Deliberately explicit: a
#: new third-party import must be added here (and to the venv) or this fails.
DISTRIBUTIONS = {
    "yaml": "pyyaml",
    "PIL": "pillow",
    "numpy": "numpy",
    "psd_tools": "psd-tools",
    "scipy": "scipy",
}

#: The interpreter floor. Every script uses PEP 604 unions and PEP 585 generics
#: inside `from __future__ import annotations`, so 3.10 is the honest floor for
#: the set as a whole; a file that needs more says so here.
MIN_PYTHON = "3.10"

#: Files that are not part of the set even if they sit in the directory.
SKIP = {"manifest.json"}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def imported_roots(path: Path) -> set[str]:
    """Top-level modules this file imports, including function-local imports."""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    roots: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                roots.add(alias.name.split(".")[0])
        elif isinstance(node, ast.ImportFrom):
            if node.level == 0 and node.module:      # ignore relative imports
                roots.add(node.module.split(".")[0])
    return roots


def local_modules(paths: list[Path]) -> set[str]:
    """The set's own module names — imports of these need no distribution."""
    return {p.stem for p in paths if p.suffix == ".py"}


def requires_for(path: Path, known_local: set[str]) -> list[str]:
    roots = imported_roots(path) - known_local
    stdlib = getattr(sys, "stdlib_module_names", frozenset())
    found, unknown = [], []
    for root in sorted(roots):
        if root in stdlib or root in known_local:
            continue
        dist = DISTRIBUTIONS.get(root)
        if dist is None:
            unknown.append(root)
        elif dist not in found:
            found.append(dist)
    if unknown:
        raise SystemExit(
            f"{path.name}: imports {', '.join(unknown)} which maps to no distribution; "
            f"add it to DISTRIBUTIONS in {Path(__file__).name} and to the venv"
        )
    return found


def entries() -> list[dict]:
    if not SET_DIR.is_dir():
        raise SystemExit(f"no script set at {SET_DIR}")

    found = sorted(
        p for p in SET_DIR.rglob("*")
        if p.is_file()
        and p.name not in SKIP
        and not p.name.startswith("._")
        # bytecode left behind by importing the set during development: never
        # part of the set, and never embedded
        and "__pycache__" not in p.parts
        and p.suffix != ".pyc"
    )
    known_local = local_modules(found)

    out = []
    for path in found:
        rel = path.relative_to(SET_DIR).as_posix()
        entry = {
            "name": path.stem,
            "file": rel,
            "kind": "template" if path.suffix == ".lua" else "script",
            "sha256": sha256(path),
        }
        if entry["kind"] == "script":
            entry["requires"] = requires_for(path, known_local)
            entry["min_python"] = MIN_PYTHON
        out.append(entry)

    names = [e["name"] for e in out]
    dupes = {n for n in names if names.count(n) > 1}
    if dupes:
        raise SystemExit(f"duplicate script names: {', '.join(sorted(dupes))}")
    return out


def build() -> dict:
    scripts = entries()
    return {
        "schema": 1,
        "generator": "tools/gen_scripts_manifest.py",
        "counts": {
            "scripts": sum(1 for e in scripts if e["kind"] == "script"),
            "templates": sum(1 for e in scripts if e["kind"] == "template"),
        },
        "scripts": {e["name"]: {k: v for k, v in e.items() if k != "name"} for e in scripts},
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate or verify share/scripts/manifest.json")
    ap.add_argument("--check", action="store_true", help="verify instead of rewrite (exit 1 if stale)")
    args = ap.parse_args()

    rendered = json.dumps(build(), indent=2, sort_keys=False) + "\n"
    if args.check:
        current = MANIFEST.read_text(encoding="utf-8") if MANIFEST.exists() else ""
        if current != rendered:
            print("manifest.json is stale — run: python3 tools/gen_scripts_manifest.py", file=sys.stderr)
            return 1
        print(f"manifest.json matches {MANIFEST.parent} ({len(json.loads(rendered)['scripts'])} files)")
        return 0

    MANIFEST.write_text(rendered, encoding="utf-8")
    data = json.loads(rendered)
    print(f"wrote {MANIFEST.relative_to(ROOT)} — "
          f"{data['counts']['scripts']} scripts, {data['counts']['templates']} templates")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
