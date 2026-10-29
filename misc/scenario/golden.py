#!/usr/bin/env python3
"""Reject scenario error goldens and roll back unsuccessful golden updates."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

SCENARIO_ROOT = Path(__file__).resolve().parents[2] / "tests" / "scenario"
ERROR_DIRECTIVE = re.compile(r"^//\s*(Error|Stacktrace|TypeCheckError):", re.MULTILINE)


def check(paths: list[Path]) -> list[str]:
    errors = []
    for path in paths:
        source = path.read_text(encoding="utf-8")
        for match in ERROR_DIRECTIVE.finditer(source):
            line = source.count("\n", 0, match.start()) + 1
            errors.append(
                f"{path}:{line}: scenario must complete without {match[1]} goldens; "
                "assert intended rejections inside the scenario"
            )
    return errors


def run(root: Path, command: list[str]) -> int:
    if not root.is_dir():
        print(f"error: scenario directory not found: {root}", file=sys.stderr)
        return 1

    paths = sorted(root.rglob("*_filetest.gno"))
    errors = check(paths)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    if not command:
        return 0

    before = {path: path.read_bytes() for path in paths}
    accepted = False
    try:
        result = subprocess.run(command, check=False)
        errors = check(paths)
        if errors:
            print("\n".join(errors), file=sys.stderr)
        accepted = result.returncode == 0 and not errors
        return 0 if accepted else 1
    finally:
        if not accepted:
            for path, source in before.items():
                if path.read_bytes() != source:
                    path.write_bytes(source)
            print("scenario golden update rejected; original files restored", file=sys.stderr)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=SCENARIO_ROOT)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    return run(args.root, command)


if __name__ == "__main__":
    sys.exit(main())
