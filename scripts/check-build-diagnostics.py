#!/usr/bin/env python3
"""Enforce CONTRIBUTING.md's warning gate on complete xcodebuild logs."""

import pathlib
import re
import sys


DIAGNOSTIC = re.compile(r"(?:^\s*|:\s+)(warning|error):")
APP_INTENTS_WARNING = (
    "warning: Metadata extraction skipped. No AppIntents.framework dependency found."
)


def unexpected_diagnostics(path):
    problems = []
    for number, line in enumerate(path.read_text().splitlines(), 1):
        match = DIAGNOSTIC.search(line)
        if not match:
            continue
        # Exempt only warnings: errors in dependencies must still fail the gate.
        if match.group(1) == "warning":
            if "/SourcePackages/" in line:
                continue
            if line[match.start(1):].strip() == APP_INTENTS_WARNING:
                continue
        problems.append(f"{path.name}:{number}: {line}")
    return problems


def main():
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 scripts/check-build-diagnostics.py <build.log> [...]")
    problems = []
    for filename in sys.argv[1:]:
        problems.extend(unexpected_diagnostics(pathlib.Path(filename)))
    if problems:
        print("Unexpected build diagnostics:\n" + "\n".join(problems), file=sys.stderr)
        return 1
    print("PASS: no unexpected build warnings or errors.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
