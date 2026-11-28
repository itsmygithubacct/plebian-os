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
    parser.add_argument("--development-carrier", action="store_true",
                        help="allow the unapproved CUDA carrier on development media")
    args = parser.parse_args()

    helper = Path(__file__).resolve().parents[1] / "provision/plebian-os-install-kilix-ollama-runtime"
    runtime = runpy.run_path(str(helper))
    pin = runtime["read_carrier_pin"](args.manifest, args.version)
    cuda = pin == runtime["CUDA_CARRIER_PIN"]
    if cuda and not args.development_carrier:
        parser.error("the CUDA carrier is awaiting release approval")
    if cuda:
        name = runtime["CUDA_GENERATION_NAME"]
        wrapper = runtime["CUDA_WRAPPER_SOURCE"]
        layout = runtime["cuda_layout"]()
        generated = {}
    else:
        name = runtime["GENERATION_NAME"]
        wrapper = runtime["WRAPPER_SOURCE"]
        layout = None
        generated = None

    with tempfile.TemporaryDirectory(dir=args.output.parent) as directory:
        work = Path(directory)
        closure = work / "closure"
        runtime["extract_carrier_archive"](args.archive, args.manifest, closure, args.version)
        generation = runtime["stage_generation"](closure, work, layout=layout, generated_files=generated)

        runtime_tree = args.output / "runtime"
        runtime_tree.mkdir(parents=True)
        generation = generation.rename(runtime_tree / name)
        launcher = runtime_tree / "ollama-current"
        launcher.write_text(wrapper, encoding="utf-8")
        launcher.chmod(0o755)

        doc_tree = args.output / "doc"
        shutil.copytree(generation / runtime["NOTICE_ROOT"], doc_tree / "notices")
        shutil.copyfile(generation / runtime["BUILD_CLOSURE"], doc_tree / "BUILD-CLOSURE")
        if cuda:
            (args.output / "cuda-default.conf").write_bytes(runtime["CUDA_PROFILE_SOURCE"])
        else:
            (doc_tree / "RELEASE-DISPOSITION").write_text(
                runtime["RELEASE_DISPOSITION_SOURCE"], encoding="ascii"
            )


if __name__ == "__main__":
    main()
