#!/usr/bin/env python3
"""Point the VS Code / Cursor Gno extension at this repository's toolchain.

gnopls resolves `gno.land/...` imports from `$GNOROOT/examples`. The GnoSwap
dependencies only exist in the linked checkout `tmp/gno` (see `make setup`), so
without this setting imports such as `gno.land/p/gnoswap/utils/v1` stay
unresolved and the editor reports errors like `undefined: utils`.

`tmp/gno/examples` cannot be used as is: `make setup` also places this
repository's packages there (the test runners need them), and gnopls then sees
two copies of each local package and reports "No packages found for open file".
This script builds an IDE-only GNOROOT, `tmp/ide/gnoroot`, made of symlinks:
the gno stdlibs plus every examples package except the local ones, which gnopls
reads from contracts/ and tests/ through the root gnowork.toml instead.

The extension passes `gno.gnoroot` to gnopls as GNOROOT, but only when GNOROOT
is not set in the editor's environment, and it does not expand
`${workspaceFolder}`. The absolute path is therefore written into the workspace
settings (`.vscode/settings.json`, git-ignored because the path is
machine-specific), keeping any other settings already there.

Usage:
    python3 misc/ide/setup.py [--gno tmp/gno] [--mirror-only]
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sys
from pathlib import Path
from typing import List, Optional

REPO_ROOT = Path(__file__).resolve().parents[2]
SETTINGS_FILE = REPO_ROOT / ".vscode" / "settings.json"

GNO_LAND_PREFIX = "gno.land/"
MODULE_RE = re.compile(r'^\s*module\s*=\s*"([^"]+)"', re.MULTILINE)
LOCAL_MODULE_DIRS = [REPO_ROOT / "contracts", REPO_ROOT / "tests" / "scenario"]

# Top-level gno checkout entries gnopls reads from GNOROOT.
GNOROOT_ENTRIES = ("gnovm", "gno.land", "tm2", "go.mod")


def local_module_dirs() -> List[str]:
    """Examples-relative directories of this repository's modules."""
    rels = []
    for root in LOCAL_MODULE_DIRS:
        for module_file in root.rglob("gnomod.toml") if root.exists() else []:
            match = MODULE_RE.search(module_file.read_text(encoding="utf-8"))
            if match and match.group(1).startswith(GNO_LAND_PREFIX):
                rels.append("gno.land/" + match.group(1)[len(GNO_LAND_PREFIX):])
    return rels


def mirror(src: Path, dst: Path, excluded: List[str], rel: str = "") -> int:
    """Recreate src under dst, leaving out excluded paths.

    Directories are created for real and only files are symlinked: gnopls walks
    packages with filepath.WalkDir, which does not descend into directory
    symlinks.
    """
    count = 0
    dst.mkdir(parents=True, exist_ok=True)
    for child in src.iterdir():
        child_rel = f"{rel}/{child.name}" if rel else child.name
        if child_rel in excluded:
            continue

        if child.is_dir():
            count += mirror(child, dst / child.name, excluded, child_rel)
        else:
            (dst / child.name).symlink_to(child.resolve())
            count += 1

    return count


def build_ide_gnoroot(gno_root: Path, ide_root: Path) -> int:
    if ide_root.exists():
        shutil.rmtree(ide_root)
    ide_root.mkdir(parents=True)

    for name in GNOROOT_ENTRIES:
        if (gno_root / name).exists():
            (ide_root / name).symlink_to(gno_root / name)

    return mirror(gno_root / "examples", ide_root / "examples", local_module_dirs())


def strip_jsonc(text: str) -> str:
    """Remove // and /* */ comments and trailing commas outside strings."""
    out = []
    i, n = 0, len(text)
    in_string = False
    while i < n:
        c = text[i]
        if in_string:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 1
            elif c == '"':
                in_string = False
        elif c == '"':
            in_string = True
            out.append(c)
        elif text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            i = n if end < 0 else end + 2
            continue
        else:
            out.append(c)
        i += 1

    return re.sub(r",(\s*[}\]])", r"\1", "".join(out))


def load_settings() -> dict:
    if not SETTINGS_FILE.exists():
        return {}

    text = SETTINGS_FILE.read_text(encoding="utf-8")
    if not text.strip():
        return {}

    return json.loads(strip_jsonc(text))


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--gno", type=Path, default=REPO_ROOT / "tmp" / "gno", help="gno checkout (default: tmp/gno)")
    parser.add_argument(
        "--out", type=Path, default=REPO_ROOT / "tmp" / "ide" / "gnoroot", help="IDE GNOROOT (default: tmp/ide/gnoroot)"
    )
    parser.add_argument(
        "--mirror-only", action="store_true", help="only rebuild the IDE GNOROOT; leave editor settings untouched"
    )
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    gno_root = args.gno.resolve()

    if not (gno_root / "examples").is_dir() or not (gno_root / "gnovm" / "stdlibs").is_dir():
        print(f"error: {gno_root} is not a gno checkout (run `make init`)", file=sys.stderr)
        return 1

    if args.mirror_only:
        linked = build_ide_gnoroot(gno_root, args.out.resolve())
        print(f"refreshed {args.out.resolve().relative_to(REPO_ROOT)}: {linked} example files linked")
        return 0

    try:
        settings = load_settings()
    except json.JSONDecodeError as err:
        print(f"error: cannot parse {SETTINGS_FILE}: {err}", file=sys.stderr)
        print(f'add this setting manually: "gno.gnoroot": "{args.out.resolve()}"', file=sys.stderr)
        return 1

    ide_root = args.out.resolve()
    linked = build_ide_gnoroot(gno_root, ide_root)
    print(f"built {ide_root.relative_to(REPO_ROOT)}: {linked} example files linked, local packages excluded")

    settings["gno.gnoroot"] = str(ide_root)

    # The toolchain checkout is large and rewritten by `make setup`; keep it out
    # of file watching and search results.
    for key in ("files.watcherExclude", "search.exclude"):
        excludes = settings.setdefault(key, {})
        excludes["**/tmp/**"] = True
        excludes["**/logs/**"] = True

    SETTINGS_FILE.parent.mkdir(parents=True, exist_ok=True)
    SETTINGS_FILE.write_text(json.dumps(settings, indent=2) + "\n", encoding="utf-8")

    print(f"wrote {SETTINGS_FILE.relative_to(REPO_ROOT)}: gno.gnoroot = {ide_root}")
    # The Makefile exports GNOROOT=tmp/gno for the CLI; only a GNOROOT coming
    # from the user's shell would also reach the editor.
    shell_gnoroot = os.environ.get("IDE_SHELL_GNOROOT", "")
    if shell_gnoroot:
        print(
            f"warning: GNOROOT={shell_gnoroot} is set in your shell; the Gno extension ignores "
            "gno.gnoroot in that case. Unset it or point it at the path above.",
            file=sys.stderr,
        )
    print("reload the editor window (or run 'Gno: Restart Language Server') to apply.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
