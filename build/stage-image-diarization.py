#!/usr/bin/env python3
"""Stage the pinned diarization converter without model weights."""

import argparse
import os
from pathlib import Path
import runpy
import subprocess
import tempfile


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    helper = Path(__file__).resolve().parents[1] / "provision/plebian-os-install-diarization-converter"
    converter = runpy.run_path(str(helper))

    default_cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    cache = Path(os.environ.get("PLEBIAN_OS_DISC_CLOSURE_CACHE")
                 or default_cache / "plebian-os/disc-closure") / "converters"
    name = f"diarization-{converter['ARCHIVE_SHA256']}.tar.zst"
    cached_archive = cache / name
    with tempfile.TemporaryDirectory(dir=args.output.parent) as directory:
        work = Path(directory)
        archive = work / name
        if cached_archive.is_file():
            converter["copy_archive"](cached_archive, archive)
        elif os.environ.get("PLEBIAN_OS_DISC_CLOSURE_OFFLINE") == "1":
            parser.exit(1, f"missing cached diarization converter archive: {name}\n")
        else:
            cache.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=cache) as temporary:
                downloaded = Path(temporary) / name
                subprocess.run([
                    "/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                    "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "20",
                    "--max-time", "900", "--max-filesize", str(converter["ARCHIVE_SIZE"]),
                    "--output", str(downloaded), converter["ARCHIVE_URL"],
                ], check=True)
                converter["verify_archive"](downloaded)
                converter["copy_archive"](downloaded, archive)
                downloaded.replace(cached_archive)

        converter["verify_archive"](archive)
        payload = work / "payload"
        converter["stage_converter"](archive, payload)
        payload.rename(args.output)


if __name__ == "__main__":
    main()
