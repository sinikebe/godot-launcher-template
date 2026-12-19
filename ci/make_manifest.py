#!/usr/bin/env python3
"""Build the update manifest the app polls, from the artifacts CI just produced.

The manifest is published as a release asset named ``manifest.json`` and fetched
by the app from ``releases/latest/download/manifest.json`` -- a path that always
redirects to the newest release, so a shipped build never has to know a release
tag, call the GitHub API, or deal with rate limits.

The artifact URLs inside it, however, are pinned to *this* release's tag rather
than to ``latest``. That matters: GitHub's CDN caches the two paths
independently, so during a release there is a window where
``latest/download/manifest.json`` still serves the previous release while
``latest/download/<game>.apk`` already serves the new one. Tag-pinned URLs make
each manifest internally consistent -- a client that gets a stale manifest simply
installs that slightly older release and catches up on its next check, instead of
pairing one release's checksum with another release's bytes and failing.

Every artifact is hashed here, and the app refuses to install a download whose
SHA-256 does not match.

A desktop app build is the executable plus whatever its export left beside it, such
as a GDExtension's libraries (#140). package_app_build.py puts those in
<stem>-<platform>.zip next to the executable, and this finds the zip by that name:
the platform's binary entry gets a "package" (the zip, hashed like any artifact)
and "files" (each file in it other than the executable, with its own size and
SHA-256). A desktop binary with no zip gets "files": [], which says the build is
the executable alone. An app that predates #140 reads only "url", and installs the
executable as it always did.

Those files reach installed apps only with a new app build. So a release that keeps
the previous release's binary_version must keep its files too: one that adds or
changes one stops here, saying what changed, rather than ship a build whose
installed apps keep the files they have. A file removed is not checked: installed
apps keep it, unused. Not checked either on a branch build (RELEASE_BRANCH set),
whose previous manifest is the default branch's latest release and not its own,
nor when APP_BUILD_FILES_CHECK is "off": a game whose libraries are rebuilt in CI
and differ on every release sets that repository variable, and raises
binary_version itself whenever installed apps need the new ones.
"""

import os
import sys

# Not this script's own directory on the import path. Run as python3 ci/<script>.py,
# Python searches ci/ before the standard library, so a compiled module committed
# there, which a diff shows only as a binary file, would stand in for argparse or
# json, in the release job too (#74). sys is built in and os is frozen, so importing
# them reads nothing from ci/; the annotations below are strings, so that no
# `from __future__ import` is needed first, which would itself be looked up in ci/.
if __name__ == "__main__":
    _HERE = os.path.dirname(os.path.realpath(__file__))
    sys.path[:] = [p for p in sys.path if os.path.realpath(p or os.curdir) != _HERE]

import argparse
import datetime
import hashlib
import json
import pathlib
import urllib.parse
import zipfile

SCHEMA_VERSION = 1
VALID_KINDS = ("binary", "content")
# The platforms whose app build is an executable with files beside it (#140).
DESKTOP_PLATFORMS = ("windows", "linux")
# Suffixes the launcher gives a file while it swaps an app build in.
RESERVED_SUFFIXES = (".launcher-new", ".launcher-old")

# The manifest is fetched on every launch, so the changelog it carries is capped.
MAX_CHANGELOG_ENTRIES = 20
# A backstop only: collect_changes.sh already caps a release's notes at this many
# lines, its last one saying how many were left out, so the in-game notes and the
# release page agree. This drops lines silently, for a changes file made otherwise.
MAX_CHANGES_PER_ENTRY = 20


def sha256_of_stream(handle) -> "str":
    digest = hashlib.sha256()
    for chunk in iter(lambda: handle.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def sha256_of(path: "pathlib.Path") -> "str":
    with path.open("rb") as handle:
        return sha256_of_stream(handle)


def parse_artifact(raw: "str") -> "tuple[str, str, pathlib.Path]":
    """Parse a ``kind:platform:path`` triple, e.g. ``binary:android:build/x.apk``."""
    try:
        kind, platform, path = raw.split(":", 2)
    except ValueError:
        raise SystemExit(f"--artifact must be kind:platform:path, got {raw!r}")
    if kind not in VALID_KINDS:
        raise SystemExit(f"unknown artifact kind {kind!r}, expected one of {VALID_KINDS}")
    resolved = pathlib.Path(path)
    if not resolved.is_file():
        raise SystemExit(f"artifact not found: {resolved}")
    return kind, platform, resolved


def unsafe_reason(path: "str") -> "str":
    """Why [path] cannot be installed beside an executable, or "" when it can.

    Kept in step with package_app_build.py and the launcher's update_service.gd,
    which refuses the same paths: this script runs without the others on its path.
    """
    if not path or path.startswith("/"):
        return "it is not a relative path"
    for part in path.split("/"):
        if part in ("", ".", ".."):
            return "it has an empty, '.' or '..' part"
        if any(c in part for c in '\\:*?"<>|') or any(ord(c) < 32 or ord(c) == 127 for c in part):
            return "it has a character Windows does not allow in a file name"
        if part.endswith((".", " ")):
            return "a part ends with '.' or a space, which Windows drops"
    if path.endswith(RESERVED_SUFFIXES):
        return "it ends like a file the launcher leaves while it swaps a build in"
    return ""


def describe_package(entry: "dict", platform: "str", path: "pathlib.Path", base_url: "str") -> "None":
    """Adds "package" and "files" to a desktop binary [entry], from the zip
    package_app_build.py left beside its executable at [path], if there is one."""
    zip_path = path.with_name(f"{path.stem}-{platform}.zip")
    if not zip_path.is_file():
        entry["files"] = []
        return
    entry["package"] = {
        "file": zip_path.name,
        "url": f"{base_url}/{zip_path.name}",
        "size": zip_path.stat().st_size,
        "sha256": sha256_of(zip_path),
    }
    files = []
    found_executable = False
    seen: "set[str]" = set()
    with zipfile.ZipFile(zip_path) as archive:
        for info in archive.infolist():
            if info.is_dir():
                continue
            reason = unsafe_reason(info.filename)
            if reason:
                raise SystemExit(f"{zip_path.name} holds {info.filename!r}, which cannot be installed: {reason}")
            # The launcher refuses two paths Windows sees as one (#140).
            if info.filename.lower() in seen:
                raise SystemExit(f"{zip_path.name} holds {info.filename!r} twice, or twice in different case, "
                                 "which cannot be installed")
            seen.add(info.filename.lower())
            with archive.open(info) as handle:
                digest = sha256_of_stream(handle)
            if info.filename == path.name:
                if digest != entry["sha256"]:
                    raise SystemExit(f"{zip_path.name} holds another {path.name} than the one published beside it")
                found_executable = True
                continue
            files.append({"path": info.filename, "size": info.file_size, "sha256": digest})
    if not found_executable:
        raise SystemExit(f"{zip_path.name} does not hold {path.name}, the executable it is the app build of")
    entry["files"] = sorted(files, key=lambda item: item["path"])


def check_files_kept(artifacts: "dict", previous: "object", binary_version: "int") -> "None":
    """Stops a release that changes the files beside an executable without a new
    binary_version: installed apps get those files only with a new app build."""
    if not isinstance(previous, dict) or previous.get("binary_version") != binary_version:
        return
    previous_binaries = previous.get("artifacts", {})
    previous_binaries = previous_binaries.get("binary", {}) if isinstance(previous_binaries, dict) else {}
    if not isinstance(previous_binaries, dict):
        return
    problems = []
    for platform, entry in sorted(artifacts["binary"].items()):
        before = previous_binaries.get(platform)
        # No list before: the previous release came from a pipeline older than #140,
        # or published no app build for this platform. Its installed apps have
        # whatever files their own install gave them, and nothing here can tell.
        if "files" not in entry or not isinstance(before, dict) or not isinstance(before.get("files"), list):
            continue
        # The main pack of a build exported with binary_format/embed_pck off is
        # <stem>.pck beside the executable. It changes with the content on every
        # release, and content packs, not app builds, carry content.
        main_pack = f"{pathlib.PurePath(entry['file']).stem}.pck"
        now = {f["path"]: f["sha256"] for f in entry["files"] if f["path"] != main_pack}
        then = {
            f["path"]: str(f.get("sha256", "")).strip().lower()
            for f in before["files"]
            if isinstance(f, dict) and isinstance(f.get("path"), str) and f["path"] != main_pack
        }
        # A file removed needs no new app build: installed apps keep it, and the new
        # content no longer uses it.
        added = sorted(set(now) - set(then))
        changed = sorted(p for p in set(now) & set(then) if now[p] != then[p])
        if not added and not changed:
            continue
        what = "; ".join(
            f"{label}: {', '.join(paths)}"
            for label, paths in (("added", added), ("changed", changed))
            if paths
        )
        problems.append(f"binary:{platform}: the files beside the executable changed ({what})")
    if problems:
        raise SystemExit(
            "\n".join(problems)
            + f"\nbinary_version is still {binary_version}, as in the previous release, so apps already "
            "installed would keep the files they have: they get these only with a new app build. Raise "
            "binary_version in version.json. If these files differ on every build, set the repository "
            "variable APP_BUILD_FILES_CHECK to off (docs/UPDATES.md, Native libraries)."
        )


def load_json(path: "pathlib.Path | None") -> "object":
    """Best-effort read; a missing or unreadable file is simply 'nothing yet'."""
    if path is None or not path.is_file():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError) as exc:
        print(f"warning: ignoring {path}: {exc}", file=sys.stderr)
        return None


def build_changelog(args, released_at: "str") -> "list[dict]":
    """This release's entry, prepended to the history the last one carried.

    A player several releases behind should see everything since their build,
    so the whole recent history travels in every manifest rather than only the
    newest entry. Older entries are dropped past MAX_CHANGELOG_ENTRIES to keep
    the manifest small -- it is fetched on every launch.
    """
    changes = load_json(args.changes_file) or []
    if not isinstance(changes, list):
        changes = []

    entry = {
        "content_version": args.content_version,
        "binary_version": args.binary_version,
        "version_name": args.version_name,
        "released_at": released_at,
        "changes": [str(c) for c in changes][:MAX_CHANGES_PER_ENTRY],
    }

    previous = load_json(args.previous_manifest)
    history: "list[dict]" = []
    if isinstance(previous, dict) and isinstance(previous.get("changelog"), list):
        history = [
            item
            for item in previous["changelog"]
            if isinstance(item, dict)
            # Guard against a rerun of the same release duplicating its entry.
            and item.get("content_version") != args.content_version
        ]

    return [entry] + history[: MAX_CHANGELOG_ENTRIES - 1]


def main() -> "int":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="owner/name on GitHub")
    parser.add_argument("--version-name", required=True)
    parser.add_argument("--binary-version", required=True, type=int)
    parser.add_argument("--content-version", required=True, type=int)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument(
        "--artifact",
        action="append",
        default=[],
        metavar="KIND:PLATFORM:PATH",
        help="repeatable; KIND is 'binary' or 'content'",
    )
    parser.add_argument(
        "--changes-file",
        type=pathlib.Path,
        help="JSON array of this release's change lines (from collect_changes.sh)",
    )
    parser.add_argument(
        "--previous-manifest",
        type=pathlib.Path,
        help="the previous release's manifest, whose changelog is carried forward",
    )
    parser.add_argument("--out", required=True, type=pathlib.Path)
    args = parser.parse_args()

    # quote() so a tag containing "+" (build metadata, as in v0.1.0+7) survives
    # every HTTP client unambiguously.
    base_url = (
        f"https://github.com/{args.repo}/releases/download/"
        f"{urllib.parse.quote(args.tag, safe='')}"
    )
    artifacts: "dict[str, dict[str, dict]]" = {kind: {} for kind in VALID_KINDS}

    for raw in args.artifact:
        kind, platform, path = parse_artifact(raw)
        artifacts[kind][platform] = {
            "file": path.name,
            "url": f"{base_url}/{path.name}",
            "size": path.stat().st_size,
            "sha256": sha256_of(path),
        }
        if kind == "binary" and platform in DESKTOP_PLATFORMS:
            describe_package(artifacts[kind][platform], platform, path, base_url)

    if os.environ.get("RELEASE_BRANCH", ""):
        print("Branch build: the files beside each executable are not compared with the previous "
              "release, which is the default branch's.")
    elif os.environ.get("APP_BUILD_FILES_CHECK", "").strip().lower() == "off":
        print("APP_BUILD_FILES_CHECK is off: the files beside each executable are not compared with "
              "the previous release.")
    else:
        check_files_kept(artifacts, load_json(args.previous_manifest), args.binary_version)

    released_at = (
        datetime.datetime.now(datetime.timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z")
    )

    manifest = {
        "schema": SCHEMA_VERSION,
        "version_name": args.version_name,
        "binary_version": args.binary_version,
        "content_version": args.content_version,
        "commit": args.commit,
        "release_tag": args.tag,
        "released_at": released_at,
        "artifacts": artifacts,
        "changelog": build_changelog(args, released_at),
    }

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(manifest, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
