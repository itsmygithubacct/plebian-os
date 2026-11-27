#!/usr/bin/env python3
"""Stage the pinned Pocket TTS converter without downloading any models."""

import argparse
import os
from pathlib import Path
import runpy
import tempfile


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    helper = Path(__file__).resolve().parents[1] / "provision/plebian-os-install-ollama-converter"
    converter = runpy.run_path(str(helper))

    default_cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    cache = Path(os.environ.get("PLEBIAN_OS_DISC_CLOSURE_CACHE")
                 or default_cache / "plebian-os/disc-closure") / "converters"
    name = f"pocket-{converter['ARCHIVE_SHA256']}.tar.gz"
    cached_archive = cache / name
    with tempfile.TemporaryDirectory(dir=args.output.parent) as directory:
        work = Path(directory)
        archive = work / name
        if cached_archive.is_file():
            converter["copy_and_verify_archive"](cached_archive, archive)
        elif os.environ.get("PLEBIAN_OS_DISC_CLOSURE_OFFLINE") == "1":
            parser.exit(1, f"missing cached Pocket TTS converter archive: {name}\n")
        else:
            cache.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=cache) as temporary:
                downloaded = Path(temporary) / name
                converter["download_archive"](downloaded, Path(temporary))
                converter["copy_and_verify_archive"](downloaded, archive)
                downloaded.replace(cached_archive)

        tree = work / "tree"
        tree.mkdir()
        converter["stage_converter_generation"](archive, tree / converter["GENERATION_NAME"])
        wrapper = tree / converter["CONVERTER_PATH"].name
        wrapper.write_text(converter["WRAPPER_SOURCE"], encoding="utf-8")
        wrapper.chmod(0o755)
        tree.rename(args.output)


if __name__ == "__main__":
    main()
