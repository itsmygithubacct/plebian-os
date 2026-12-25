#!/usr/bin/env python3
"""Hard-link equal Debian packages and installer kernels in an unpacked disc.

xorriso stores the data of hard-linked files once. Debian's installer disc
shares its firmware packages and kernel this way. Unpacking it makes separate
copies, and the disc's package repository repeats packages from Debian's pool.
"""

import argparse
import hashlib
import os
from pathlib import Path
import stat


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def link_repeated(root: Path) -> tuple[int, int]:
    sizes: dict[int, list[Path]] = {}
    for current, _directories, names in os.walk(root):
        for name in sorted(names):
            path = Path(current, name)
            if path.suffix in (".deb", ".udeb") or name == "vmlinuz":
                info = path.lstat()
                if stat.S_ISREG(info.st_mode) and info.st_size:
                    sizes.setdefault(info.st_size, []).append(path)
    linked = saved = 0
    for size, paths in sorted(sizes.items()):
        if len(paths) == 1:
            continue
        kept: dict[str, Path] = {}
        for path in sorted(paths):
            first = kept.setdefault(digest(path), path)
            if first is path or first.samefile(path):
                continue
            # Never leave a gap where a package was: replace in one step.
            temporary = path.with_name(path.name + ".link")
            os.link(first, temporary)
            os.replace(temporary, path)
            linked += 1
            saved += size
    return linked, saved


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    linked, saved = link_repeated(args.root)
    print(f"    {linked} repeated files share their data, {saved} bytes saved")


if __name__ == "__main__":
    main()
