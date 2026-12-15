"""A2 lane commands taken from the 0.2.3 installed-source gate runner.

Each lane runs in a fresh scratch clone. Clean-console is a systemd user
unit around the same commands, not a second copy of the suite definition.
"""

from __future__ import annotations

from pathlib import Path

LANES = (
    "kilix",
    "pleb",
    "kilix-95",
    "kilix-content",
    "kilix-license",
    "kilix-needle",
    "kilix-tui-utils",
)

LANE_KEYS = {
    "kilix": "KILIX_REF",
    "pleb": "PLEB_REF",
    "kilix-95": "KILIX95_REF",
    "kilix-content": "KILIX_CONTENT_REF",
    "kilix-license": "KILIX_LICENSE_REF",
    "kilix-needle": "KILIX_NEEDLE_REF",
    "kilix-tui-utils": "KILIX_TUI_UTILS_REF",
}


def commands_for(lane: str, workflow_runs: dict[str, str] | None = None) -> list[tuple[str, list[str]]]:
    workflow_runs = workflow_runs or {}
    if lane == "kilix":
        rows = [
            ("state-build", ["scripts/build-state-library.sh", "--print-path"]),
            ("host", ["python3", "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"]),
            ("state-c", ["make", "--no-print-directory", "-C", "third_party/kilix-state", "test"]),
            (
                "state-python",
                [
                    "env", "PYTHONPATH=third_party/kilix-state/python/src",
                    "python3", "-m", "unittest", "discover",
                    "-s", "third_party/kilix-state/python/tests", "-p", "test_*.py",
                ],
            ),
            (
                "telemetry",
                [
                    "env", "PYTHONPATH=third_party/kilix-telemetry/src",
                    "python3", "-m", "unittest", "discover",
                    "-s", "third_party/kilix-telemetry/tests", "-p", "test_*.py",
                ],
            ),
            (
                "transcript",
                [
                    "env",
                    "PYTHONPATH=third_party/kilix-transcript-clean/src:third_party/kilix-transcript-clean/tests",
                    "python3",
                    "-m",
                    "unittest",
                    "discover",
                    "-s",
                    "third_party/kilix-transcript-clean/tests",
                    "-p",
                    "test_*.py",
                ],
            ),
            (
                "frame-presenter",
                [
                    "python3",
                    "-m",
                    "unittest",
                    "discover",
                    "-s",
                    "third_party/kitty-frame-presenter/tests",
                    "-p",
                    "test_*.py",
                ],
            ),
        ]
        if "syntax" in workflow_runs:
            rows.append(("syntax", ["bash", "-e", "-c", workflow_runs["syntax"]]))
        if "desktop" in workflow_runs:
            rows.append(("desktop", ["bash", "-e", "-c", workflow_runs["desktop"]]))
        return rows
    if lane == "kilix-95":
        return [("full-with-runtime", ["python3", "tests/run.py"])]
    if lane == "pleb":
        rows = [
            (
                "full",
                ["xvfb-run", "-a", "-s", "-screen 0 1280x1024x24", "python3", "-m", "unittest", "discover", "-s", "tests", "-v"],
            )
        ]
        if "syntax" in workflow_runs:
            rows.append(
                (
                    "syntax",
                    ["xvfb-run", "-a", "-s", "-screen 0 1280x1024x24", "bash", "-e", "-c", workflow_runs["syntax"]],
                )
            )
        return rows
    if lane == "kilix-content":
        return [("check", ["make", "--no-print-directory", "check"])]
    if lane == "kilix-license":
        return [("check", ["make", "--no-print-directory", "check"])]
    if lane == "kilix-needle":
        return [
            ("ready", ["make", "--no-print-directory", "all"]),
            ("test", ["make", "--no-print-directory", "test"]),
        ]
    if lane == "kilix-tui-utils":
        return [("full", ["python3", "tests/run.py"])]
    raise KeyError(lane)


REQUIRED_WORKFLOW = {
    "kilix": (
        ("syntax", "Check shell and Python syntax"),
        ("desktop", "Run desktop tests"),
    ),
    "pleb": (("syntax", "Parse and lint scripts"),),
}

KILIX_FIXTURE_WORKFLOW = (
    ("qwen", "Fetch the exact Qwen provider for preparation fixtures"),
    ("shared", "Fetch pinned shared-source and distribution fixtures"),
)

KILIX_FIXTURE_VARIABLES = {
    "KILIX_QWEN_PROVIDER_TEST_SOURCE",
    "KILIX_VOICE_TEST_SOURCE",
    "KILIX_TUI_UTILS_TEST_SOURCE",
    "KILIX_DEVICE_LEASE_TEST_SOURCE",
    "KILIX_PLEB_TEST_SOURCE",
    "KILIX_OS_TEST_SOURCE",
}

OS_WORKFLOW = (
    ("closure", "F120 authority profile tests"),
    ("syntax", "Parse and lint scripts"),
)


def kilix_fixture_variables(steps: dict[str, str]) -> set[str]:
    """Newer Kilix workflows pin a separate monitor checkout for the OMP sizer."""
    names = KILIX_FIXTURE_VARIABLES.copy()
    sizer = "KILIX_OMP_SIZER_TEST_SOURCE"
    if sizer in steps["shared"]:
        names.add(sizer)
    return names


def workflow_commands(repo: Path, required: tuple) -> tuple[dict[str, str], list[str]]:
    path = repo / ".github" / "workflows" / "test.yml"
    text = path.read_text() if path.is_file() else ""
    found: dict[str, str] = {}
    missing: list[str] = []
    for key, title in required:
        body = workflow_run(text, title) if text else None
        if body:
            found[key] = body
        else:
            missing.append(title)
    return found, missing


def workflow_run(text: str, name: str) -> str | None:
    """Return the ``run`` body of a GitHub Actions step, without a YAML parser."""

    lines = text.splitlines()
    target = f"name: {name}"
    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped != f"- {target}" and stripped != target:
            continue
        for cursor in range(index + 1, min(index + 30, len(lines))):
            row = lines[cursor]
            if row.strip().startswith("- name:") or (row.startswith("  ") is False and row.endswith(":")):
                break
            if not row.strip().startswith("run:"):
                continue
            rest = row.split("run:", 1)[1]
            if rest.strip() not in {"", "|", ">", "|-", ">-"}:
                return rest.strip()
            block: list[str] = []
            indent: int | None = None
            for body in lines[cursor + 1 :]:
                if body.strip() == "":
                    block.append("")
                    continue
                width = len(body) - len(body.lstrip(" "))
                if indent is None:
                    indent = width
                if width < indent:
                    break
                block.append(body[indent:])
            return "\n".join(block).strip() or None
    return None
