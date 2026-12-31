#!/usr/bin/env python3
"""Kill the packaged release, update, and install guards.

The retired closure-selector runner remains at
tests/run_f109_guard_mutations.py. This runner is the release A4 gate.
It copies the repository, disables one shipped guard at a time, and
requires the corresponding control to fail its assertion. A zero exit
means every declared mutant was killed. A survivor exits 1. A baseline
failure, an ambiguous edit, or a test error exits 2. A baseline that
skips or runs no tests is a failure even when its status is zero.
"""

import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CASE = "tests.test_current_a4_guards.CurrentReleaseGuardTests."
FIRSTBOOT = "tests.test_packaged_firstboot.PackagedFirstbootTests."
FAILED = re.compile(r"^FAILED \((.*)\)\s*$", re.M)
RAN = re.compile(r"^Ran (\d+) tests? in ", re.M)
OK_SUMMARY = re.compile(r"^OK(?: \((.*)\))?$", re.M)


@dataclass(frozen=True)
class Mutation:
    name: str
    path: str
    old: str
    new: str
    tests: tuple[str, ...]
    occurrences: int = 1


def _t(name: str) -> tuple[str, ...]:
    return (CASE + name,)


UPDATE = "provision/plebian-os-update.sh"
PROVISION = "provision/plebian-os-provision.sh"
INSTALL_MAP = "debian/install-map"
REMASTER = "build/remaster-iso.sh"

_UPDATE_LINE = (
    "plebian-os-tools     0755 provision/plebian-os-update.sh"
    "                      /usr/bin/plebian-os-update"
)
_IMAGE_COPY = 'cp "$HERE/provision/plebian-os-update.sh"        "$EXTRACT/plebian-os/"\n'
_STATUS = (
    'status="$(dpkg-query -W -f \'${db:Status-Status}\' "$1" 2>/dev/null)"'
    ' && [ "$status" = installed ]'
)

MUTATIONS = (
    Mutation(
        "packaged update returns before the checkout updater",
        UPDATE,
        '        packaged_os_update "$@"\n        exit $?',
        '        packaged_os_update "$@"\n        true # mutation: checkout path still runs',
        _t("test_packaged_update_does_not_continue_into_the_checkout"),
    ),
    Mutation(
        "packaged update refuses a release target",
        UPDATE,
        '    if [ "$#" -gt 1 ]; then\n'
        '        printf \'Unsupported packaged update options: %s\\n\' "$*" >&2\n'
        "        return 2\n"
        "    fi",
        "    if false; then\n"
        '        printf \'Unsupported packaged update options: %s\\n\' "$*" >&2\n'
        "        return 2\n"
        "    fi",
        _t("test_packaged_update_refuses_a_release_target"),
    ),
    Mutation(
        "packaged update refuses rollback",
        UPDATE,
        "            *) printf 'unknown packaged update option: %s\\n' \"$1\" >&2; return 2 ;;",
        "            *) ;; # mutation: unknown option falls through to apt",
        _t("test_packaged_update_refuses_rollback"),
    ),
    Mutation(
        "interrupted recovery does not run a package command",
        UPDATE,
        '            --recover-interrupted) echo "$recovery" >&2; return 1 ;;',
        '            --recover-interrupted) apt-get install --reinstall task-pleb-desktop; echo "$recovery" >&2; return 0 ;;',
        _t("test_interrupted_recovery_does_not_run_a_package_command"),
    ),
    Mutation(
        "source check does not upgrade",
        UPDATE,
        '            --check-source-checkouts) echo "apt owns updates on this packaged installation."; return 0 ;;',
        '            --check-source-checkouts) echo "apt owns updates on this packaged installation."; ;;',
        _t("test_source_check_does_not_upgrade"),
    ),
    Mutation(
        "revalidate is refused on a packaged install",
        UPDATE,
        '            --revalidate-current) echo "--revalidate-current requires a checkout installation." >&2; return 1 ;;',
        "            --revalidate-current) ;; # mutation: revalidate continues into apt",
        _t("test_revalidate_current_is_refused_when_packaged"),
    ),
    Mutation(
        "upgrade is limited to already installed versions",
        UPDATE,
        "apt-get upgrade --only-upgrade",
        "apt-get upgrade",
        _t("test_upgrade_uses_only_upgrade"),
    ),
    Mutation(
        "upgrade failure is returned",
        UPDATE,
        '    "${elevate[@]}" apt-get upgrade --only-upgrade "${installed_packages[@]}" || return',
        '    "${elevate[@]}" apt-get upgrade --only-upgrade "${installed_packages[@]}" || true',
        _t("test_upgrade_failure_is_returned"),
    ),
    Mutation(
        "package index failure stops the upgrade",
        UPDATE,
        '    [ "$(id -u)" = 0 ] || elevate=(sudo)\n    "${elevate[@]}" apt-get update || return',
        '    [ "$(id -u)" = 0 ] || elevate=(sudo)\n    "${elevate[@]}" apt-get update || true',
        _t("test_update_failure_stops_the_upgrade"),
    ),
    Mutation(
        "policy failure stops the upgrade",
        UPDATE,
        '    LC_ALL=C apt-cache policy "${installed_packages[@]}" || return',
        '    LC_ALL=C apt-cache policy "${installed_packages[@]}" || true',
        _t("test_policy_failure_stops_the_upgrade"),
    ),
    Mutation(
        "success names apt recovery",
        UPDATE,
        '    "${elevate[@]}" apt-get upgrade --only-upgrade "${installed_packages[@]}" || return\n'
        '    echo "$recovery"',
        '    "${elevate[@]}" apt-get upgrade --only-upgrade "${installed_packages[@]}" || return\n'
        '    echo "To roll back, install the previous release\'s frozen suite."',
        _t("test_success_names_apt_recovery"),
    ),
    Mutation(
        "a bare update does not restart the display manager",
        UPDATE,
        '    if [ "$restart" = 1 ]; then',
        '    if [ "$restart" != 2 ]; then # mutation: restart even when not requested',
        _t("test_bare_update_does_not_restart_the_display_manager"),
    ),
    Mutation(
        "restart option is honored",
        UPDATE,
        "            --restart) restart=1 ;;",
        "            --restart) ;; # mutation: restart flag stays off",
        _t("test_restart_option_restarts_the_display_manager"),
    ),
    Mutation(
        "upgrade names only installed members",
        UPDATE,
        '        if package_is_installed "$package"; then\n'
        '            installed_packages+=("$package")\n'
        "        fi",
        "        if true; then\n"
        '            installed_packages+=("$package")\n'
        "        fi",
        _t("test_upgrade_names_only_installed_members"),
    ),
    Mutation(
        "a residual task package stays on the checkout path",
        UPDATE,
        _STATUS,
        _STATUS.replace('[ "$status" = installed ]', '[ -n "$status" ]'),
        _t("test_residual_task_package_stays_on_the_checkout_path"),
    ),
    Mutation(
        "packaged update does not call the selector",
        UPDATE,
        '    [ "$(id -u)" = 0 ] || elevate=(sudo)\n'
        '    "${elevate[@]}" apt-get update || return\n'
        '    LC_ALL=C apt-cache policy "${installed_packages[@]}" || return',
        '    [ "$(id -u)" = 0 ] || elevate=(sudo)\n'
        "    plebian-os-select-closure\n"
        '    "${elevate[@]}" apt-get update || return\n'
        '    LC_ALL=C apt-cache policy "${installed_packages[@]}" || return',
        _t("test_packaged_update_does_not_call_the_selector"),
    ),
    Mutation(
        "packaged help does not offer rollback",
        UPDATE,
        "            -h|--help)\n"
        '                echo "Usage: plebian-os-update [--restart | --check-source-checkouts]"\n'
        '                echo "$recovery"\n'
        "                return 0 ;;",
        "            -h|--help)\n"
        '                echo "Usage: plebian-os-update [--restart | --rollback | --check-source-checkouts]"\n'
        '                echo "$recovery"\n'
        "                return 0 ;;",
        _t("test_packaged_help_does_not_offer_rollback"),
    ),
    Mutation(
        "packaged provision does not install the selector",
        PROVISION,
        "    if package_is_installed pleb && package_is_installed kilix; then\n"
        '        log "packaged install does not install the closure selector"\n'
        "        return 0\n"
        "    fi\n"
        '    local SELECTOR_SRC="" cand',
        "    if false; then\n"
        '        log "packaged install does not install the closure selector"\n'
        "        return 0\n"
        "    fi\n"
        '    local SELECTOR_SRC="" cand',
        _t("test_packaged_provision_does_not_install_the_selector"),
    ),
    Mutation(
        "checkout provision still installs the selector",
        PROVISION,
        "    if package_is_installed pleb && package_is_installed kilix; then\n"
        '        log "packaged install does not install the closure selector"\n'
        "        return 0\n"
        "    fi",
        "    if true; then\n"
        '        log "packaged install does not install the closure selector"\n'
        "        return 0\n"
        "    fi",
        _t("test_checkout_provision_installs_the_selector"),
    ),
    Mutation(
        "config-files is not an installed package",
        PROVISION,
        _STATUS,
        _STATUS.replace('[ "$status" = installed ]', '[ -n "$status" ]'),
        _t("test_config_files_is_not_an_installed_package"),
    ),
    Mutation(
        "a checkout preview stays on the source path",
        PROVISION,
        '    if [ "$DRY_RUN" = 1 ] && [ "$SELF_DIR" != "$PLEBIAN_OS_SBINDIR" ]; then',
        "    if false; then",
        _t("test_checkout_preview_is_not_a_packaged_install"),
    ),
    Mutation(
        "a deployed preview uses the installed packages",
        PROVISION,
        ' && [ "$SELF_DIR" != "$PLEBIAN_OS_SBINDIR" ]; then',
        "; then",
        (FIRSTBOOT + "test_deployed_preview_selects_packages_without_calling_autologin",),
    ),
    Mutation(
        "residual kilix is not a packaged install",
        PROVISION,
        "    package_is_installed pleb && package_is_installed kilix\n}",
        "    package_is_installed pleb\n}",
        _t("test_residual_kilix_is_not_a_packaged_install"),
    ),
    Mutation(
        "packaged installation refuses incomplete dictation settings before apt",
        PROVISION,
        "    collect_voice_pin_problems problems\n"
        "    check_packaged_voice_source problems\n"
        '    [ "${#problems[@]}" -gt 0 ] || return 0',
        "    return 0",
        (FIRSTBOOT + "test_packaged_voice_preflight_refuses_each_missing_pin",),
    ),
    Mutation(
        "packaged provision does not clone os source",
        PROVISION,
        '    if packages_provide_pleb_and_kilix && { [ ! -f "$KILIX_DIR/kilix" ] || [ ! -x "$KILIX_DIR/kilix" ]; }; then\n'
        '        log "packaged install does not clone plebian-os source"\n'
        "        return 0\n"
        "    fi",
        "    if false; then\n"
        '        log "packaged install does not clone plebian-os source"\n'
        "        return 0\n"
        "    fi",
        _t("test_packaged_provision_does_not_clone_os_source"),
    ),
    Mutation(
        "pleb version must match the release",
        PROVISION,
        '    [ "$pleb_version" = "pleb $PLEBIAN_OS_VERSION" ] \\',
        '    [ "$pleb_version" = "$pleb_version" ] \\',
        _t("test_pleb_version_must_match_the_release"),
    ),
    Mutation(
        "kilix version must match the release",
        PROVISION,
        '    [ "$kilix_version" = "$PLEBIAN_OS_VERSION" ] \\',
        '    [ "$kilix_version" = "$kilix_version" ] \\',
        _t("test_kilix_version_must_match_the_release"),
    ),
    Mutation(
        "tools package does not ship the selector",
        INSTALL_MAP,
        _UPDATE_LINE,
        _UPDATE_LINE + "\n"
        "plebian-os-tools     0755 provision/plebian-os-select-closure.sh"
        "         /usr/bin/plebian-os-select-closure",
        _t("test_tools_package_does_not_ship_the_selector"),
    ),
    Mutation(
        "installer image does not carry the selector",
        REMASTER,
        _IMAGE_COPY,
        _IMAGE_COPY + 'cp "$HERE/provision/plebian-os-select-closure.sh" "$EXTRACT/plebian-os/"\n',
        _t("test_installer_image_does_not_carry_the_selector"),
    ),
)


def _piece(body: str, name: str) -> int:
    for part in body.split(","):
        part = part.strip()
        if part.startswith(name + "="):
            return int(part.split("=", 1)[1])
    return 0


def run_tests(root: Path, tests: tuple[str, ...], scratch: str) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ)
    env["TMPDIR"] = scratch
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run(
        [sys.executable, "-m", "unittest", *tests],
        cwd=root,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def mutation_scratch() -> str | None:
    """Directory for mutant trees.

    ``TMPDIR`` is the caller's choice. When it is unset, the platform
    temporary directory is used. A missing directory is a setup failure.
    """
    configured = os.environ.get("TMPDIR", "")
    candidate = configured if configured else tempfile.gettempdir()
    if os.path.isdir(candidate) and os.access(candidate, os.W_OK):
        return candidate
    print(f"mutation scratch is not writable: {candidate}", file=sys.stderr)
    return None


def baseline_passed(result: subprocess.CompletedProcess[str], expected: int) -> bool:
    """True only when every requested control ran and none were skipped.

    Unittest returns 0 when every selected test was skipped. A result that
    reports no tests can also be handed back with status 0. Neither result
    exercised the guards.
    """
    if expected < 1 or result.returncode != 0:
        return False
    text = result.stdout + "\n" + result.stderr
    if "NO TESTS RAN" in text:
        return False
    ran = RAN.findall(text)
    summaries = OK_SUMMARY.findall(text)
    if not ran or not summaries:
        return False
    if int(ran[-1]) != expected:
        return False
    return summaries[-1] == ""


def outcome(result: subprocess.CompletedProcess[str]) -> str:
    text = result.stdout + "\n" + result.stderr
    if result.returncode == 0:
        return "pass"
    failed = FAILED.search(text)
    if failed is None:
        return "setup"
    body = failed.group(1)
    if _piece(body, "errors") or _piece(body, "failures") < 1:
        return "setup"
    if "AssertionError" not in text or "FAIL:" not in text:
        return "setup"
    return "killed"


def assertion_line(result: subprocess.CompletedProcess[str]) -> str:
    for line in (result.stdout + "\n" + result.stderr).splitlines():
        if "AssertionError" in line:
            return line.strip()
    return "assertion failed"


def apply_mutation(path: Path, mutation: Mutation) -> str | None:
    source = path.read_text()
    observed = source.count(mutation.old)
    if observed != mutation.occurrences:
        return f"expected {mutation.occurrences} mutation sites, found {observed}"
    updated = source.replace(mutation.old, mutation.new, mutation.occurrences)
    if updated == source:
        return "replacement did not change the file"
    if updated.count(mutation.new) < 1:
        return "replacement text is absent"
    if mutation.old not in mutation.new and updated.count(mutation.old) != 0:
        return "old text remained after replacement"
    if mutation.old in mutation.new and updated.count(mutation.new) != source.count(mutation.new) + mutation.occurrences:
        return "replacement did not land once per site"
    path.write_text(updated)
    if path.suffix == ".sh":
        syntax = subprocess.run(
            ["bash", "-n", str(path)],
            capture_output=True,
            text=True,
            check=False,
        )
        if syntax.returncode != 0:
            return "mutated shell does not parse: " + syntax.stderr.strip()
    return None


def main() -> int:
    if not MUTATIONS:
        print("no mutations declared", file=sys.stderr)
        return 2
    seen = {}
    for mutation in MUTATIONS:
        if not mutation.tests or not mutation.old or mutation.old == mutation.new:
            print(f"invalid mutation declaration: {mutation.name}", file=sys.stderr)
            return 2
        key = (mutation.path, mutation.old)
        if key in seen:
            print(
                f"ambiguous site {mutation.path!r} shared by {seen[key]!r} and {mutation.name!r}",
                file=sys.stderr,
            )
            return 2
        seen[key] = mutation.name

    scratch = mutation_scratch()
    if scratch is None:
        return 2

    unique_tests = tuple(dict.fromkeys(test for item in MUTATIONS for test in item.tests))
    baseline = run_tests(ROOT, unique_tests, scratch)
    if not baseline_passed(baseline, len(unique_tests)):
        print("baseline controls failed; mutation result is invalid", file=sys.stderr)
        sys.stderr.write(baseline.stdout + baseline.stderr)
        return 2

    killed = 0
    for index, mutation in enumerate(MUTATIONS, 1):
        with tempfile.TemporaryDirectory(dir=scratch) as td:
            mutant = Path(td) / "plebian-os"
            shutil.copytree(
                ROOT,
                mutant,
                ignore=shutil.ignore_patterns(".git", "__pycache__", "*.pyc"),
                symlinks=True,
            )
            problem = apply_mutation(mutant / mutation.path, mutation)
            if problem is not None:
                print(
                    f"[INVALID {index}/{len(MUTATIONS)}] {mutation.name}: {problem}",
                    file=sys.stderr,
                )
                return 2
            result = run_tests(mutant, mutation.tests, scratch)
            kind = outcome(result)
            if kind == "pass":
                print(f"[SURVIVED {index}/{len(MUTATIONS)}] {mutation.name}", file=sys.stderr)
                return 1
            if kind != "killed":
                print(
                    f"[INVALID {index}/{len(MUTATIONS)}] {mutation.name}: "
                    "test errored instead of failing an assertion",
                    file=sys.stderr,
                )
                sys.stderr.write(result.stdout + result.stderr)
                return 2
            killed += 1
            print(f"[KILLED {index}/{len(MUTATIONS)}] {mutation.name}: {assertion_line(result)}")
    if killed != len(MUTATIONS):
        print("mutation tally does not match the declared set", file=sys.stderr)
        return 2
    print(f"mutations killed: {killed}/{len(MUTATIONS)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
