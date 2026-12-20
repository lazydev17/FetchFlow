#!/usr/bin/env python3
"""Fail-closed release state guard for FetchFlow.

Validates that a release attempt targets a canonical, unique, strictly newer
version with no existing release (published, prerelease, or draft) for the tag
and no unreleased draft/prerelease state in flight.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from release_version import ReleaseVersion, VersionError, parse_tag  # noqa: E402


class ReleaseGuardError(ValueError):
    """Raised when release state is unsafe to proceed."""


def _parse_event_bool(value: str, name: str) -> bool:
    normalized = value.strip().lower()
    if normalized not in {"true", "false"}:
        raise ReleaseGuardError(f"{name} must be 'true' or 'false', got {value!r}.")
    return normalized == "true"


def _load_json_list(path: str, label: str) -> list[dict]:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ReleaseGuardError(f"Unable to read {label} from {path!r}: {exc}") from exc
    if not isinstance(data, list) or not all(isinstance(item, dict) for item in data):
        raise ReleaseGuardError(f"{label} at {path!r} must be a JSON array of objects.")
    return data


def _version_key(version: ReleaseVersion) -> tuple[int, int, int]:
    return (version.major, version.minor, version.patch)


def _collect_existing_tags(tags: list[dict]) -> dict[str, tuple[ReleaseVersion, str]]:
    existing: dict[str, tuple[ReleaseVersion, str]] = {}
    for entry in tags:
        name = entry.get("name")
        commit = entry.get("commit")
        if not isinstance(name, str) or not name or not isinstance(commit, str) or not commit:
            raise ReleaseGuardError(f"Malformed tag entry in tag listing: {entry!r}")
        if not name.startswith("v"):
            continue
        try:
            parsed = parse_tag(name)
        except VersionError as exc:
            raise ReleaseGuardError(f"Existing release-like tag {name!r} is not a valid version tag: {exc}") from exc
        if name in existing:
            raise ReleaseGuardError(f"Duplicate tag entry for {name!r} in tag listing.")
        existing[name] = (parsed, commit)
    return existing


def _collect_releases(releases: list[dict]) -> list[tuple[str, ReleaseVersion, dict]]:
    collected: list[tuple[str, ReleaseVersion, dict]] = []
    for release in releases:
        tag_name = release.get("tag_name")
        if not isinstance(tag_name, str) or not tag_name:
            raise ReleaseGuardError(f"Malformed release entry (missing tag_name): {release!r}")
        if not tag_name.startswith("v"):
            continue
        try:
            parsed = parse_tag(tag_name)
        except VersionError as exc:
            raise ReleaseGuardError(f"Existing release tag {tag_name!r} is not a valid version tag: {exc}") from exc
        collected.append((tag_name, parsed, release))
    return collected


def previous_published_tag(releases: list[dict]) -> str | None:
    published = [
        parsed
        for _, parsed, release in _collect_releases(releases)
        if not bool(release.get("draft")) and not bool(release.get("prerelease"))
    ]
    if not published:
        return None
    return max(published, key=_version_key).tag


def validate_release_state(
    *,
    event: str,
    tag: str,
    head: str,
    tag_commit: str,
    event_created: str,
    event_forced: str,
    head_is_ancestor: bool,
    tags: list[dict],
    releases: list[dict],
) -> ReleaseVersion:
    if event not in {"push", "workflow_dispatch"}:
        raise ReleaseGuardError(f"Unsupported release event {event!r}.")

    try:
        target = parse_tag(tag)
    except VersionError as exc:
        raise ReleaseGuardError(str(exc)) from exc

    if not head or not tag_commit or head != tag_commit:
        raise ReleaseGuardError(
            f"Checked-out HEAD {head!r} does not match tag {tag!r} commit {tag_commit!r}."
        )
    if not head_is_ancestor:
        raise ReleaseGuardError(f"Release tag {tag!r} must point to a commit reachable from main.")

    if event == "push":
        created = _parse_event_bool(event_created, "github.event.created")
        forced = _parse_event_bool(event_forced, "github.event.forced")
        if not created or forced:
            raise ReleaseGuardError(
                f"Refusing to release {tag!r} from a push event that did not create a new tag "
                f"(created={created}, forced={forced}). Existing or updated tags cannot be reused."
            )

    existing_tags = _collect_existing_tags(tags)
    if target.tag not in existing_tags:
        raise ReleaseGuardError(f"Target tag {target.tag!r} does not exist in the repository tag listing.")
    listed_version, listed_commit = existing_tags[target.tag]
    if listed_commit != tag_commit:
        raise ReleaseGuardError(
            f"Target tag {target.tag!r} resolves to {listed_commit!r}, expected {tag_commit!r}."
        )
    if _version_key(listed_version) != _version_key(target):
        raise ReleaseGuardError(f"Target tag {target.tag!r} has inconsistent version metadata.")

    existing_releases = _collect_releases(releases)

    target_releases = [release for tag_name, _, release in existing_releases if tag_name == target.tag]
    if target_releases:
        raise ReleaseGuardError(
            f"Refusing to release {target.tag!r}: a release (published, prerelease, or draft) "
            "already exists for this tag. Existing releases are never overwritten."
        )

    in_flight = [
        tag_name
        for tag_name, _, release in existing_releases
        if bool(release.get("draft")) or bool(release.get("prerelease"))
    ]
    if in_flight:
        raise ReleaseGuardError(
            "Existing draft or prerelease release(s) must be published or removed before another "
            f"release can start: {', '.join(sorted(in_flight))}."
        )

    other_versions: list[tuple[str, ReleaseVersion]] = [
        (f"tag {name}", parsed)
        for name, (parsed, _) in existing_tags.items()
        if name != target.tag
    ]
    other_versions.extend(
        (f"release {tag_name}", parsed)
        for tag_name, parsed, _ in existing_releases
        if tag_name != target.tag
    )

    for label, existing in sorted(other_versions, key=lambda item: _version_key(item[1])):
        if _version_key(existing) == _version_key(target):
            raise ReleaseGuardError(
                f"Refusing to reuse version {target.version}: {label} already uses that version."
            )
        if existing.build == target.build:
            raise ReleaseGuardError(
                f"Refusing {target.tag}: build number {target.build} collides with existing {label} "
                f"({existing.tag}, build {existing.build})."
            )
        if _version_key(existing) > _version_key(target):
            raise ReleaseGuardError(
                f"Refusing non-increasing release {target.tag}: existing {label} ({existing.tag}) is newer."
            )

    return target


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Fail-closed guard for FetchFlow release state.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    check = subparsers.add_parser("check", help="Validate tag, release, and version ordering state.")
    check.add_argument("--event", required=True, choices=("push", "workflow_dispatch"))
    check.add_argument("--tag", required=True)
    check.add_argument("--head", required=True)
    check.add_argument("--tag-commit", required=True)
    check.add_argument("--event-created", default="")
    check.add_argument("--event-forced", default="")
    check.add_argument("--head-is-ancestor-of-main", required=True)
    check.add_argument("--tags-json", required=True)
    check.add_argument("--releases-json", required=True)
    check.add_argument(
        "--github-output",
        metavar="FILE",
        default="",
        help="Append previous_published_tag output to a GitHub Actions GITHUB_OUTPUT file.",
    )
    args = parser.parse_args(argv[1:])

    if args.command != "check":
        parser.error(f"Unsupported command: {args.command}")

    try:
        head_is_ancestor = _parse_event_bool(args.head_is_ancestor_of_main, "--head-is-ancestor-of-main")
        tags = _load_json_list(args.tags_json, "tags")
        releases = _load_json_list(args.releases_json, "releases")
        target = validate_release_state(
            event=args.event,
            tag=args.tag,
            head=args.head,
            tag_commit=args.tag_commit,
            event_created=args.event_created,
            event_forced=args.event_forced,
            head_is_ancestor=head_is_ancestor,
            tags=tags,
            releases=releases,
        )
        previous_tag = previous_published_tag(releases)
        if args.github_output:
            with Path(args.github_output).open("a", encoding="utf-8") as output:
                output.write(f"previous_published_tag={previous_tag or ''}\n")
    except (ReleaseGuardError, OSError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    print(f"Release guard passed: tag={target.tag}, version={target.version}, build={target.build}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
