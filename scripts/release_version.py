#!/usr/bin/env python3
"""Validate FetchFlow release tags and compute Sparkle build numbers.

FetchFlow encodes MARKETING_VERSION into CFBundleVersion as:

    MAJOR * 10000 + MINOR * 100 + PATCH

That encoding is collision-free only when MINOR and PATCH are in 0..99 and
tags are canonical SemVer without leading zeros. Release tooling must use this
module instead of reimplementing the arithmetic.
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass
from pathlib import Path

TAG_RE = re.compile(r"^v(?P<major>0|[1-9][0-9]*)\.(?P<minor>0|[1-9][0-9]*)\.(?P<patch>0|[1-9][0-9]*)$")
MAX_MAJOR = 9999
MAX_MINOR = 99
MAX_PATCH = 99


class VersionError(ValueError):
    """Raised when a release tag is not a valid FetchFlow release version."""


@dataclass(frozen=True)
class ReleaseVersion:
    tag: str
    major: int
    minor: int
    patch: int

    @property
    def version(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"

    @property
    def build(self) -> int:
        return self.major * 10000 + self.minor * 100 + self.patch


def parse_tag(raw_tag: str) -> ReleaseVersion:
    match = TAG_RE.fullmatch(raw_tag)
    if match is None:
        raise VersionError(
            f"Invalid release tag {raw_tag!r}. Expected canonical vMAJOR.MINOR.PATCH "
            "with no leading zeros (e.g. v1.0.2)."
        )

    major = int(match.group("major"))
    minor = int(match.group("minor"))
    patch = int(match.group("patch"))

    if major > MAX_MAJOR or minor > MAX_MINOR or patch > MAX_PATCH:
        raise VersionError(
            f"Release tag {raw_tag!r} is outside the supported build-number range: "
            f"MAJOR must be 0..{MAX_MAJOR}, MINOR and PATCH must be 0..{MAX_MINOR}/0..{MAX_PATCH} "
            "(MINOR/PATCH >= 100 would collide with the next MAJOR/MINOR build number)."
        )

    return ReleaseVersion(tag=raw_tag, major=major, minor=minor, patch=patch)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Validate a FetchFlow release tag and compute its build number.")
    parser.add_argument("tag", help="Release tag, e.g. v1.0.2")
    parser.add_argument(
        "--format",
        choices=("text", "tsv"),
        default="text",
        help="Output format: human-readable text (default) or tab-separated tag/version/build.",
    )
    parser.add_argument(
        "--github-output",
        metavar="FILE",
        help="Append tag, version, and build outputs to a GitHub Actions GITHUB_OUTPUT file.",
    )
    args = parser.parse_args(argv[1:])

    try:
        parsed = parse_tag(args.tag)
    except VersionError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if args.github_output:
        with Path(args.github_output).open("a", encoding="utf-8") as output:
            output.write(f"tag={parsed.tag}\n")
            output.write(f"version={parsed.version}\n")
            output.write(f"build={parsed.build}\n")

    if args.format == "tsv":
        print(f"{parsed.tag}\t{parsed.version}\t{parsed.build}")
    else:
        print(f"Target tag: {parsed.tag}, version: {parsed.version}, build: {parsed.build}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
