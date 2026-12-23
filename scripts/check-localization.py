#!/usr/bin/env python3
"""Fails when text shown on screen has no Korean translation.

The compiler lists every localizable string it sees (including the ones in the RigKit
package, which all resolve from the app's bundle). This compares that list with
App/Localizable.xcstrings.

Usage: build with SWIFT_EMIT_LOC_STRINGS=YES, then
  scripts/check-localization.py <DerivedData>
"""
import json
import re
import sys
from pathlib import Path

LANGUAGES = ["ko"]
# Not in the app's window: command line helpers, and the Debug-only crash tool.
SKIPPED = ("CrashLab", "RigDisplayWorker", "RigMonitorWorker", "RigSupervisor", "RigSystemHelper", "RecoveryKit", "Sparkle")

root = Path(__file__).resolve().parent.parent


def placeholders(text: str) -> list[str]:
    return sorted(re.findall(r"%(?:\d+\$)?((?:ll|l)?[du@]|%)", text))


def values(node: dict) -> list[str]:
    if "stringUnit" in node:
        return [node["stringUnit"]["value"]]
    return [v for child in node.values() if isinstance(child, dict) for v in values(child)]


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    used: dict[str, str] = {}
    for file in Path(sys.argv[1]).glob("Build/Intermediates.noindex/**/*.stringsdata"):
        if any(name in str(file) for name in SKIPPED):
            continue
        data = json.loads(file.read_text())
        source = Path(data["source"])
        # A deleted file can leave its output behind.
        if not source.exists():
            continue
        for item in data["tables"].get("Localizable", []):
            used.setdefault(item["key"], f"{source.name}:{item['location']['startingLine']}")
    if not used:
        print("check-localization: no string data; build with SWIFT_EMIT_LOC_STRINGS=YES", file=sys.stderr)
        return 2

    strings = json.loads((root / "App/Localizable.xcstrings").read_text())["strings"]
    problems = []
    for key, where in sorted(used.items()):
        if not key:
            continue
        entry = strings.get(key)
        if entry is None:
            problems.append(f"{where}: not in the catalog: {key!r}")
        elif entry.get("shouldTranslate", True):
            for language in LANGUAGES:
                translated = entry.get("localizations", {}).get(language)
                if translated is None:
                    problems.append(f"{where}: no {language}: {key!r}")
                elif any(placeholders(v) != placeholders(key) for v in values(translated)):
                    problems.append(f"{where}: {language} has other placeholders: {key!r}")
    problems += [f"App/Localizable.xcstrings: no longer used: {key!r}" for key in strings if key not in used]
    print("\n".join(problems) or f"check-localization: {len(used)} strings, all translated")
    return 1 if problems else 0


sys.exit(main())
