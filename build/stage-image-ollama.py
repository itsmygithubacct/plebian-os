#!/usr/bin/env python3
"""Stage a verified Ollama carrier as files owned by the image package."""

import argparse
from pathlib import Path
import runpy
import shutil
import tempfile


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("archive", type=Path)
    parser.add_argument("version")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    helper = Path(__file__).resolve().parents[1] / "provision/plebian-os-install-kilix-ollama-runtime"
    runtime = runpy.run_path(str(helper))
    with tempfile.TemporaryDirectory(dir=args.output.parent) as directory:
        work = Path(directory)
        closure = work / "closure"
        runtime["extract_carrier_archive"](args.archive, args.manifest, closure, args.version)
        generation = runtime["stage_generation"](closure, work)

        runtime_tree = args.output / "runtime"
        runtime_tree.mkdir(parents=True)
        generation = generation.rename(runtime_tree / runtime["GENERATION_NAME"])
        launcher = runtime_tree / "ollama-current"
        launcher.write_text(runtime["WRAPPER_SOURCE"], encoding="utf-8")
        launcher.chmod(0o755)

        doc_tree = args.output / "doc"
        shutil.copytree(generation / runtime["NOTICE_ROOT"], doc_tree / "notices")
        shutil.copyfile(generation / runtime["BUILD_CLOSURE"], doc_tree / "BUILD-CLOSURE")
        (doc_tree / "RELEASE-DISPOSITION").write_text(
            runtime["RELEASE_DISPOSITION_SOURCE"], encoding="ascii"
        )


if __name__ == "__main__":
    main()
