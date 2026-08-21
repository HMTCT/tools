#!/usr/bin/env python3

import argparse
import re
from pathlib import Path


PM_MACRO_RE = re.compile(
    r'\bSIMPLE_DEV_PM_OPS\s*\(\s*'
    r'([A-Za-z_][A-Za-z0-9_]*)\s*,\s*'
    r'([A-Za-z_][A-Za-z0-9_]*)\s*,\s*'
    r'([A-Za-z_][A-Za-z0-9_]*)\s*\)'
)

MAYBE_UNUSED_RE = re.compile(
    r'\bstatic\s+int\s+__maybe_unused\s+'
    r'([A-Za-z_][A-Za-z0-9_]*)\s*\('
)


def process_file(path: Path, dry_run: bool) -> bool:
    try:
        text = path.read_text()
    except (UnicodeDecodeError, OSError):
        return False

    original = text

    # 1. Convert SIMPLE_DEV_PM_OPS -> DEFINE_SIMPLE_DEV_PM_OPS
    matches = list(PM_MACRO_RE.finditer(text))

    if not matches:
        return False

    pm_ops = set()
    callbacks = set()

    for match in matches:
        pm_ops.add(match.group(1))
        callbacks.add(match.group(2))
        callbacks.add(match.group(3))

    text = text.replace(
        "SIMPLE_DEV_PM_OPS",
        "DEFINE_SIMPLE_DEV_PM_OPS"
    )

    # 2. Remove __maybe_unused from callbacks belonging to the
    #    SIMPLE_DEV_PM_OPS we converted.
    for callback in callbacks:
        pattern = re.compile(
            r'(\bstatic\s+int)\s+__maybe_unused\s+'
            + re.escape(callback)
            + r'(\s*\()'
        )
        text = pattern.sub(r'\1 ' + callback + r'\2', text)

    # 3. Convert .pm = &<pm_ops> to pm_sleep_ptr(&<pm_ops>)
    for pm_op in pm_ops:
        pattern = re.compile(
            r'(\.pm\s*=\s*)&'
            + re.escape(pm_op)
            + r'(\s*,)'
        )

        text = pattern.sub(
            r'\1pm_sleep_ptr(&' + pm_op + r')\2',
            text
        )

    if text == original:
        return False

    if dry_run:
        print(f"would modify: {path}")
    else:
        path.write_text(text)
        print(f"modified: {path}")

    return True


def main():
    parser = argparse.ArgumentParser(
        description="Convert SIMPLE_DEV_PM_OPS to DEFINE_SIMPLE_DEV_PM_OPS"
    )
    parser.add_argument("directory", type=Path)
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show files that would be changed without modifying them",
    )

    args = parser.parse_args()

    if not args.directory.is_dir():
        parser.error(f"not a directory: {args.directory}")

    extensions = {
        ".c",
        ".h",
    }

    count = 0

    for path in args.directory.rglob("*"):
        if not path.is_file():
            continue

        if path.suffix not in extensions:
            continue

        if process_file(path, args.dry_run):
            count += 1

    print(f"{count} file(s) {'would be ' if args.dry_run else ''}modified")


if __name__ == "__main__":
    main()