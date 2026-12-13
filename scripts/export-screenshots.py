#!/usr/bin/env python3
"""Turn the screenshots a UI test run attached to its result into PNG files.

    export-screenshots.py RESULT.xcresult OUTPUT_DIR [--height PIXELS]

The tests attach each picture as "<language>-<screen>" (for example "en-01-main"). The files
end up as OUTPUT_DIR/<language>/<screen>.png. With --height, each file is scaled to that
height (macOS `sips`), which keeps the repository small. The script fails if a picture that
should be there is missing.
"""

import argparse
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

LANGUAGES = ("nb", "en")
SCREENS = ("01-main", "02-switch-cooler", "03-choose-cooler", "04-settings", "05-diagnostics")

# Xcode adds "_<index>_<UUID>" to the attachment's name.
SUFFIX = re.compile(r"_\d+_[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$")


def attachments(node):
    """Every attachment record in the exported manifest, whatever the nesting."""
    if isinstance(node, dict):
        if "exportedFileName" in node:
            yield node
        for value in node.values():
            yield from attachments(value)
    elif isinstance(node, list):
        for value in node:
            yield from attachments(value)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("result", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--height", type=int, default=0)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory() as raw:
        raw_dir = Path(raw)
        subprocess.run(
            ["xcrun", "xcresulttool", "export", "attachments", "--path", str(args.result), "--output-path", str(raw_dir)],
            check=True,
        )
        manifest = json.loads((raw_dir / "manifest.json").read_text())
        found = {}
        for item in attachments(manifest):
            name = Path(item.get("suggestedHumanReadableName") or "").stem
            name = SUFFIX.sub("", name)
            match = re.fullmatch(r"(%s)-(.+)" % "|".join(LANGUAGES), name)
            if not match:
                print(f"skipping attachment {name!r}")
                continue
            found[(match.group(1), match.group(2))] = raw_dir / item["exportedFileName"]

        missing = [(l, s) for l in LANGUAGES for s in SCREENS if (l, s) not in found]
        if missing:
            print("missing screenshots:", missing, file=sys.stderr)
            print("found:", sorted(found), file=sys.stderr)
            return 1

        for (language, screen), source in sorted(found.items()):
            target = args.output / language / f"{screen}.png"
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
            if args.height:
                subprocess.run(["sips", "--resampleHeight", str(args.height), str(target)], check=True, capture_output=True)
            print(f"wrote {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
