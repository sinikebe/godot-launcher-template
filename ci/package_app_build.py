#!/usr/bin/env python3
"""Put one desktop app build into the release directory (#140).

Godot exports a desktop app build as an executable plus, for a game that uses a
GDExtension, the extension's libraries beside it: a GDExtension library cannot be
loaded from a pack, so the export writes it next to the executable (and a
library's dependencies wherever its .gdextension file says, a subfolder
included). Measured with Godot 4.7: the Windows export writes them even with
binary_format/embed_pck on, and the exported game loads them from beside the
executable, and fails to when they are not there.

So the executable alone is not the app build. This copies the executable into the
release directory, as before, and when the export left any other file it also
writes <stem>-<platform>.zip: the executable and every other file, at the paths
the export gave them. That zip is the app build a player downloads by hand, and
the one the launcher installs from; make_manifest.py finds it by that name and
lists what it holds.

An export with nothing beside the executable gets no zip, so a game that uses no
GDExtension publishes exactly what it did before.

A symbolic link in the export, such as a library's soname link, goes into the zip
as a copy of the file it points to, which must be inside the export. A Linux
executable must be an x86_64 build: it is published as <stem>.x86_64, and the
launcher installs a Linux build only on a machine of the architecture its name
says.

Usage:
    python3 ci/package_app_build.py --platform windows --export-dir build/windows \\
        --executable Game.exe --release-dir build/release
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
import pathlib
import shutil
import stat
import zipfile

# The platforms whose app build the launcher installs file by file. Android's APK
# carries its libraries inside it.
DESKTOP_PLATFORMS = ("windows", "linux")

# Suffixes the launcher gives a file while it swaps an app build in. A file of the
# build's own with one of them would be taken for a leftover of that swap.
RESERVED_SUFFIXES = (".launcher-new", ".launcher-old")

# A fixed time for every zip entry, so exporting the same files twice gives the
# same zip, and the same checksum.
ZIP_TIME = (1980, 1, 1, 0, 0, 0)

# e_machine of an x86_64 ELF file.
ELF_MACHINE_X86_64 = 62


def elf_machine(path: "pathlib.Path") -> "int | None":
    """The e_machine of the ELF file at [path], or None when it is not one."""
    with path.open("rb") as handle:
        head = handle.read(20)
    if len(head) < 20 or head[:4] != b"\x7fELF":
        return None
    return int.from_bytes(head[18:20], "little" if head[5] == 1 else "big")


def unsafe_reason(path: "str") -> "str":
    """Why [path] cannot be installed beside an executable, or "" when it can.

    The same rules as make_manifest.py and the launcher's update_service.gd: a
    relative path with "/" between its parts, no part empty, "." or "..", and
    nothing Windows would read differently from Linux.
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


def package_name(executable: "str", platform: "str") -> "str":
    """<stem>-<platform>.zip, the name make_manifest.py looks for."""
    return f"{pathlib.PurePath(executable).stem}-{platform}.zip"


def main() -> "int":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--platform", required=True, choices=DESKTOP_PLATFORMS)
    parser.add_argument("--export-dir", required=True, type=pathlib.Path)
    parser.add_argument("--executable", required=True, help="the executable's file name in the export directory")
    parser.add_argument("--release-dir", required=True, type=pathlib.Path)
    args = parser.parse_args()

    if "/" in args.executable or "\\" in args.executable or unsafe_reason(args.executable):
        raise SystemExit(f"::error::--executable must be a plain file name, got {args.executable!r}")
    executable = args.export_dir / args.executable
    if not executable.is_file():
        raise SystemExit(f"::error::{executable} does not exist: the {args.platform} export did not produce it.")
    machine = elf_machine(executable) if args.platform == "linux" else None
    if machine is not None and machine != ELF_MACHINE_X86_64:
        raise SystemExit(f"::error::{executable} is not an x86_64 build (ELF machine {machine}), but is published "
                         "as one, and launchers on x86_64 would install it. Set binary_format/architecture to "
                         "x86_64 in the \"Linux\" export preset.")
    export_root = args.export_dir.resolve()

    others: "list[str]" = []
    # Windows sees one file where Linux sees two that differ only in case, and the
    # launcher refuses such a list, on every platform.
    seen = {args.executable.lower()}
    for path in sorted(args.export_dir.rglob("*")):
        if path.is_symlink():
            # Zipped as a copy of what it points to, which must be a file of the export.
            target = path.resolve()
            if not target.is_file() or not target.is_relative_to(export_root):
                raise SystemExit(f"::error::{path} is a symbolic link to {target}, which is not a file inside "
                                 f"{args.export_dir}; an app build holds only files of its own.")
        if not path.is_file() or path == executable:
            continue
        relative = path.relative_to(args.export_dir).as_posix()
        reason = unsafe_reason(relative)
        if reason:
            raise SystemExit(f"::error::{path} cannot be installed beside the executable: {reason}.")
        if relative.lower() in seen:
            raise SystemExit(f"::error::{path} differs only in case from another file of the build, "
                             "which Windows cannot tell apart and the launcher refuses.")
        seen.add(relative.lower())
        others.append(relative)

    args.release_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(executable, args.release_dir / args.executable)
    print(f"{args.platform}: {args.executable}")

    zip_path = args.release_dir / package_name(args.executable, args.platform)
    # A zip left by an earlier run must not be published for an export that no
    # longer has anything beside its executable.
    zip_path.unlink(missing_ok=True)
    if not others:
        print(f"{args.platform}: nothing beside the executable, so no zip.")
        return 0

    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for relative in [args.executable] + others:
            source = args.export_dir / relative
            info = zipfile.ZipInfo(relative, date_time=ZIP_TIME)
            info.compress_type = zipfile.ZIP_DEFLATED
            # Unix permissions in the high bits, which unzip restores: the
            # executable must stay executable for a player who unzips it on Linux.
            mode = stat.S_IMODE(source.stat().st_mode)
            if relative == args.executable:
                mode |= 0o755
            info.external_attr = (stat.S_IFREG | mode) << 16
            with source.open("rb") as reader, archive.open(info, "w") as writer:
                shutil.copyfileobj(reader, writer, 1024 * 1024)
    for relative in others:
        print(f"{args.platform}:   + {relative}")
    print(f"{args.platform}: {zip_path.name} holds the executable and {len(others)} file(s) beside it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
