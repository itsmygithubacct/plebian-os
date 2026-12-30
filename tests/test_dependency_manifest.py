import os
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SHELL_LESSON_PREREQ_PACKAGES = {
    "bash",
    "coreutils",
    "diffutils",
    "findutils",
    "gawk",
    "grep",
    "procps",
    "python3",
    "sed",
    "util-linux",
}

VOICE_ARCHIVE_PREREQUISITE_PACKAGES = {
    "coreutils",  # sha256sum
    "curl",
    "unzip",
}

# The checkout build of the model store's CPU inference runtime uses CMake.
LOCAL_BUILD_PREREQUISITE_PACKAGES = {
    "build-essential",
    "cmake",
}

PLAYALONG_RUNTIME_PACKAGES = {"libsdl2-2.0-0", "libsndfile1"}
PLAYALONG_BUILD_PACKAGES = {"libsdl2-dev", "libsndfile1-dev", "pkg-config"}

# These share install-deps groups with runtime packages. The rest of the
# checkout build dependencies come from the group named "build toolchain".
BUILD_PACKAGES_OUTSIDE_TOOLCHAIN = {
    # The late desktop task supplies these headers even when pkgsel is offline.
    "zlib1g-dev", "libfreetype-dev", "libfontconfig-dev",
    "libsqlite3-dev", "libssl-dev", "libpng-dev",
    "libssh2-1-dev", "libbrotli-dev", "libpipewire-0.3-dev",
    "libonnxruntime-dev", "libsamplerate0-dev",
    "gcc", "clang", "autoconf", "autoconf-archive", "automake", "bison",
    "ccache", "device-tree-compiler", "flex", "libconfuse-dev", "libncurses-dev",
    "libtool", "ninja-build", "scons",
}

BASE_BROWSER_PACKAGES = {"chromium"}
LAZY_BROWSER_PACKAGES = {"firefox-esr"}
DESKTOP_SCREENSHOT_PACKAGES = {"xfce4-screenshooter"}
DISPLAY_ARRANGER_PACKAGES = {"python3-tk", "python3-xlib", "x11-xserver-utils"}
DESKTOP_CAPTURE_PACKAGES = {
    "pipewire", "pipewire-bin", "wireplumber", "gstreamer1.0-pipewire", "gstreamer1.0-x",
    "gstreamer1.0-plugins-base", "gstreamer1.0-plugins-good", "gir1.2-gst-plugins-base-1.0", "gir1.2-gtk-3.0", "python3-gi-cairo",
}
DESKTOP_SERVICE_PACKAGES = {
    "accountsservice",
    "xss-lock", "i3lock", "libxss1", "libx11-6", "libxres1", "xfce4-power-manager", "xfconf", "lxpolkit",
    "blueman", "pulseaudio-module-bluetooth", "udisks2", "udiskie", "gnome-disk-utility",
    "cups", "cups-client", "system-config-printer", "system-config-printer-udev",
    "pavucontrol", "ibus", "ibus-gtk", "ibus-gtk3", "ibus-gtk4", "orca", "at-spi2-core",
    "python3-dbus", "python3-gi", "gir1.2-notify-0.7",
    "xdg-utils", "desktop-file-utils", "shared-mime-info",
}

# X keeps no clipboard store: a selection lives only as long as the client that
# owns it, so without a manager, copying in an app and closing it loses the
# content. autocutsel holds the selection on the session's behalf; xclip is not
# required for that, but it is how the next clipboard report gets diagnosed.
CLIPBOARD_PACKAGES = {"autocutsel", "xclip"}

F115_EXCLUDED_BASE_PACKAGES = {
    "libvips42t64",
    "gir1.2-vips-8.0",
    "libmagickcore-7.q16-10",
    "imagemagick-7-common",
}

VULKAN_RUNTIME_PACKAGES = {"libvulkan1", "mesa-vulkan-drivers"}
VULKAN_NOUVEAU_PACKAGES = {"firmware-nvidia-graphics"}
VULKAN_QUALIFICATION_PACKAGES = {"vulkan-tools"}
VULKAN_TTS_CONVERTER_PACKAGES = {
    "python3-torch=2.6.0+dfsg-7",
    "python3-numpy=1:2.2.4+ds-1",
    "python3-sentencepiece=0.2.0-1+b3",
    "python3-protobuf=3.21.12-11+deb13u1",
    "python3-yaml=6.0.2-1+b2",
    "python3-tqdm=4.67.1-5",
}
VULKAN_TTS_BUILD_PACKAGES = {
    "libvulkan-dev=1.4.309.0-1",
    "glslc=2025.2-1",
}

F100_SANDBOX_PACKAGES = {
    "bubblewrap=0.11.0-2+deb13u1",
    "libseccomp2=2.6.0-2",
}

# The session's TERM is xterm-kitty. Kilix installs the engine's own entry
# into the session user's ~/.terminfo, but root, sudo and every other account
# read the system database, so the packaged entry is what keeps a strict
# ncurses program from meeting an unknown terminal there.
TERMINFO_PACKAGES = {"kitty-terminfo"}

# Native Wayland clients are presented through Kilix's shared nested
# compositor layer. Weston is deliberately absent from the base image because
# Kilix Waydroid installs its exact version with the Android first-use closure.
NESTED_WAYLAND_PACKAGES = {"weston"}

# Catalog-pinned PDF Conversion builds a hash-locked standard venv independently
# of uv. The 0.1.9 release also installs verified uv as system tooling, but both
# package paths retain the converter's complete standard-Python runtime.
PDF_RUNTIME_PREREQUISITE_PACKAGES = {"python3", "python3-venv"}

# Browsers remain useful fallbacks, but the desktop release promises a native
# PDF file handler with printing, forms, and annotation support.
DEFAULT_PDF_VIEWER_PACKAGES = {"okular", "evince"}

# Evince does not open raster images. The desktop needs a still-image viewer
# on both install paths so a PNG or JPEG from a file manager is not handed
# only to the browser.
DEFAULT_IMAGE_VIEWER_PACKAGES = {"feh"}

# PDF Conversion's page OCR runs the Tesseract program with English data on
# both install paths, so a scan converts without a first-use model.
PDF_PAGE_OCR_PACKAGES = {"tesseract-ocr", "tesseract-ocr-eng"}

# The checkout installer builds the terminal viewer's native Poppler/Cairo core.
PDF_VIEWER_BUILD_PACKAGES = {
    "build-essential",
    "pkg-config",
    "zlib1g-dev",
    "libcairo2-dev",
    "libglib2.0-dev",
    "libpoppler-glib-dev",
}

# The checkout build of Kilix NVR links its database through SQLite's C interface.
NVR_BUILD_PACKAGES = {"libsqlite3-dev", "zlib1g-dev"}

COMPRESSION_PREREQUISITE_PACKAGES = {
    "python3",
    "python3-venv",
    "zlib1g",
    "libbz2-1.0",
    "liblzma5",
    "libzstd1",
    "zstd",
    "bzip2",
    "xz-utils",
    "zip",
    "unzip",
    "ca-certificates",
}

HARDWARE_DISCOVERY_PACKAGES = {
    "pciutils",
    "usbutils",
    "dmidecode",
    "lshw",
    "lm-sensors",
    "util-linux",
    "kmod",
    "ethtool",
    "smartmontools",
    "nvme-cli",
}

PERFORMANCE_QUALIFICATION_PACKAGES = {"linux-perf"}

# The checkout installer supplies the pkg-config modules used to build pinned IceWM.
ICEWM_BUILD_PACKAGES = {
    "build-essential",
    "cmake",
    "pkg-config",
    "libx11-dev",
    "libxext-dev",
    "libxrandr-dev",
    "libxft-dev",
    "libfontconfig-dev",
    "libxrender-dev",
    "libxcomposite-dev",
    "libxcursor-dev",
    "libxdamage-dev",
    "libxfixes-dev",
    "libimlib2-dev",
}


def preseed_packages():
    text = (ROOT / "preseed" / "preseed.cfg").read_text()
    match = re.search(r"^d-i pkgsel/include string (.+)$",
                      text.replace("\\\n", " "), flags=re.MULTILINE)
    if not match:
        raise AssertionError("preseed pkgsel/include block not found")
    return set(match.group(1).split())


def install_deps_packages(group=None):
    text = (ROOT / "provision" / "install-deps.sh").read_text()
    block = re.search(r"^DEP_GROUPS=\(\n(.*?)^\)$", text, re.MULTILINE | re.DOTALL)
    if not block:
        raise AssertionError("install-deps DEP_GROUPS not found")
    pkgs = set()
    for label, packages in re.findall(r'^[ \t]*"([^"|]+)\|([^"]+)"', block.group(1), re.MULTILINE):
        if group is None or label == group:
            pkgs.update(packages.split())
    if not pkgs:
        raise AssertionError(f"No packages found in DEP_GROUPS for {group!r}")
    return pkgs


def package_names(packages):
    return {token.partition("=")[0] for token in packages}


def additive_packages(array_name):
    """Packages from one named additive array in install-deps.sh.

    Every additive group uses the "::" separator so the base-set parser cannot
    see it, which means a parser that reads *all* "::" lines would merge the
    qualification group with the optional Vulkan lanes. Each array is therefore
    read by name, and a missing or renamed array is an error rather than an
    empty set that silently passes a disjointness assertion.
    """
    text = (ROOT / "provision" / "install-deps.sh").read_text()
    match = re.search(rf"^{array_name}=\(\n(?P<body>.*?)^\)",
                      text, flags=re.MULTILINE | re.DOTALL)
    if match is None:
        raise AssertionError(f"install-deps {array_name} not found")
    pkgs = set()
    for entry in re.finditer(r'^\s*"[^"]+ :: ([^"]+)"',
                             match.group("body"), flags=re.MULTILINE):
        pkgs.update(entry.group(1).split())
    if not pkgs:
        raise AssertionError(f"install-deps {array_name} is empty")
    return pkgs


def qualification_packages():
    return additive_packages("QUAL_GROUPS")


def _release_pins() -> dict[str, str]:
    pins = {}
    for line in (ROOT / "releases" / "0.2.3.env").read_text().splitlines():
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        pins[key] = value
    return pins


def _git_show(repo: str, rev: str, path: str) -> str | None:
    """Return a file at a local commit. None when that commit is not present."""
    kind = subprocess.run(
        ["git", "-C", repo, "cat-file", "-t", rev],
        capture_output=True, text=True,
    )
    if kind.returncode != 0 or kind.stdout.strip() != "commit":
        return None
    shown = subprocess.run(
        ["git", "-C", repo, "show", f"{rev}:{path}"],
        capture_output=True, text=True,
    )
    if shown.returncode != 0:
        raise AssertionError(f"could not read {rev}:{path} from {repo}: {shown.stderr}")
    return shown.stdout


def _pleb_runtime_packages(text: str) -> list[str]:
    chunk = text[text.index("ensure_system_deps()"):]
    body = chunk[chunk.index("deps=(") + len("deps=("):]
    depth = 1
    end = None
    for index, char in enumerate(body):
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                end = index
                break
    if end is None:
        raise AssertionError("pleb deps array did not close")
    names = []
    for line in body[:end].splitlines():
        names.extend(line.split("#", 1)[0].split())
    return names


def _kilix_debian_packages(text: str) -> list[str]:
    chunk = text[text.index("debian_install()"):]
    rest = chunk[chunk.index('local pkgs="') + len('local pkgs="'):]
    body = rest[:rest.index('"')].replace("\\", " ")
    return [token for token in body.split() if token != "$jack_dev"]


class DependencyManifestTests(unittest.TestCase):
    def test_capture_has_a_video_session_manager_on_both_install_paths(self):
        for packages in (preseed_packages(), install_deps_packages()):
            self.assertLessEqual(DESKTOP_CAPTURE_PACKAGES, packages)
            self.assertNotIn("pipewire-pulse", packages)

    def test_display_arranger_prerequisites_are_on_both_install_paths(self):
        self.assertLessEqual(DISPLAY_ARRANGER_PACKAGES, preseed_packages())
        self.assertLessEqual(DISPLAY_ARRANGER_PACKAGES, install_deps_packages())

    def test_qualification_group_is_not_in_the_base_image(self):
        qual = qualification_packages()
        self.assertEqual(qual, {"xserver-xephyr"})
        self.assertTrue(qual.isdisjoint(install_deps_packages()))
        self.assertTrue(qual.isdisjoint(preseed_packages()))

    def test_qualification_cli_installs_its_group_in_dry_run(self):
        result = subprocess.run(
            ["bash", str(ROOT / "provision" / "install-deps.sh"),
             "--dry-run", "--qualification"],
            text=True,
            capture_output=True,
            check=False,
            env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                 "LC_ALL": "C"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("installing group: qualification nested X",
                      result.stdout)
        self.assertIn("xserver-xephyr", result.stdout)

    def test_vulkan_runtime_is_in_base_and_nouveau_firmware_is_opt_in(self):
        nouveau = additive_packages("VULKAN_NOUVEAU_GROUPS")
        self.assertEqual(nouveau, VULKAN_NOUVEAU_PACKAGES)
        for base in (install_deps_packages(), preseed_packages()):
            self.assertLessEqual(VULKAN_RUNTIME_PACKAGES, base)
            self.assertTrue(nouveau.isdisjoint(base))

    def test_vulkan_tools_are_qualification_only(self):
        tools = additive_packages("QUAL_VULKAN_GROUPS")
        self.assertEqual(tools, VULKAN_QUALIFICATION_PACKAGES)
        self.assertTrue(tools.isdisjoint(install_deps_packages()))
        self.assertTrue(tools.isdisjoint(preseed_packages()))
        self.assertTrue(tools.isdisjoint(qualification_packages()))

    def test_vulkan_modes_select_the_exact_dry_run_closures(self):
        installer = ROOT / "provision" / "install-deps.sh"

        def output(*args):
            result = subprocess.run(
                ["bash", str(installer), "--dry-run", *args],
                capture_output=True, text=True, check=False,
                env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                     "LC_ALL": "C"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout

        base = output()
        for package in VULKAN_RUNTIME_PACKAGES:
            self.assertIn(package, base)
        for package in VULKAN_NOUVEAU_PACKAGES | VULKAN_QUALIFICATION_PACKAGES:
            self.assertNotIn(package, base)

        generic = output("--vulkan")
        for package in VULKAN_RUNTIME_PACKAGES:
            self.assertIn(package, generic)
        for package in VULKAN_NOUVEAU_PACKAGES | VULKAN_QUALIFICATION_PACKAGES:
            self.assertNotIn(package, generic)

        nouveau = output("--vulkan-nouveau")
        for package in VULKAN_RUNTIME_PACKAGES | VULKAN_NOUVEAU_PACKAGES:
            self.assertIn(package, nouveau)
        for package in VULKAN_QUALIFICATION_PACKAGES:
            self.assertNotIn(package, nouveau)

        qualified = output("--qualification", "--vulkan")
        for package in (VULKAN_RUNTIME_PACKAGES
                        | VULKAN_QUALIFICATION_PACKAGES):
            self.assertIn(package, qualified)
        for package in VULKAN_NOUVEAU_PACKAGES:
            self.assertNotIn(package, qualified)

    def test_pocket_tts_converter_is_opt_in_and_never_in_an_image(self):
        converter = additive_packages("VULKAN_TTS_CONVERTER_GROUPS")
        build = additive_packages("VULKAN_TTS_BUILD_GROUPS")
        self.assertEqual(converter, VULKAN_TTS_CONVERTER_PACKAGES)
        self.assertEqual(build, VULKAN_TTS_BUILD_PACKAGES)
        # These entries carry an exact version, while the base and preseed sets
        # carry bare names. Compare on the name alone: comparing the versioned
        # strings would be disjoint from anything and could never fail.
        # Zell uses NumPy in the base image, and Kilix's local models build
        # llama.cpp's Vulkan backend with libvulkan-dev and glslc, which the
        # desktop now installs by default. The model-conversion toolchain and
        # its pinned versions still belong to the optional closure.
        optional_names = {item.split("=", 1)[0] for item in converter | build} - {
            "python3-numpy", "libvulkan-dev", "glslc"}
        for other in (install_deps_packages(), preseed_packages(),
                      qualification_packages()):
            # Strip on both sides. A base set may itself carry a versioned
            # entry, and comparing a bare name against a versioned string is
            # disjoint from everything, which is how this assertion was
            # vacuous in the first place.
            self.assertTrue(optional_names.isdisjoint(
                {item.split("=", 1)[0] for item in other}))

    def test_vulkan_tts_selects_the_converter_and_implies_the_runtime(self):
        installer = ROOT / "provision" / "install-deps.sh"

        def output(*args):
            result = subprocess.run(
                ["bash", str(installer), "--dry-run", *args],
                capture_output=True, text=True, check=False,
                env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                     "LC_ALL": "C"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout

        tts = output("--vulkan-tts")
        for package in (VULKAN_TTS_CONVERTER_PACKAGES | VULKAN_TTS_BUILD_PACKAGES
                        | VULKAN_RUNTIME_PACKAGES):
            self.assertIn(package, tts)
        for package in VULKAN_NOUVEAU_PACKAGES | VULKAN_QUALIFICATION_PACKAGES:
            self.assertNotIn(package, tts)

        for package in VULKAN_TTS_CONVERTER_PACKAGES | VULKAN_TTS_BUILD_PACKAGES:
            self.assertNotIn(package, output())
            self.assertNotIn(package, output("--vulkan"))

    def test_model_converter_mode_selects_exact_packages_without_gpu_build_tools(self):
        result = subprocess.run(
            ["bash", str(ROOT / "provision/install-deps.sh"),
             "--dry-run", "--model-converters"],
            env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
            text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        for package in VULKAN_TTS_CONVERTER_PACKAGES:
            self.assertIn(package, result.stdout)
        for package in VULKAN_TTS_BUILD_PACKAGES | VULKAN_NOUVEAU_PACKAGES:
            self.assertNotIn(package, result.stdout)

    def test_provision_selects_converter_dependencies_before_helper_installation(self):
        source = (ROOT / "provision/plebian-os-provision.sh").read_text()
        start = source.index('log "installing runtime dependencies via $DEPS_SCRIPT"')
        end = source.index('\nnormalize_accounts_service_package_directory', start)
        self.assertLess(end, source.index('\ninstall_model_setup_software\n'))
        with tempfile.TemporaryDirectory() as td:
            helper = Path(td) / 'deps'
            helper.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
            for dry, packaged in (('0', '0'), ('0', '1'), ('1', '0'), ('1', '1')):
                env = {"PATH": "/usr/bin:/bin", "DEPS_SCRIPT": str(helper),
                       "DRY_RUN": dry, "PACKAGED": packaged, "UV_VERSION_PIN": "", "UV_INSTALLER_SHA256": "",
                       "UV_INSTALLER_MAX_BYTES": ""}
                result = subprocess.run(
                    ['bash', '-c', 'set -eu\nlog() { :; }\ndie() { exit 1; }\n'
                     'packages_provide_pleb_and_kilix() { [ "$PACKAGED" = 1 ]; }\n' + source[start:end]],
                    env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('--model-converters', result.stdout.splitlines())
                self.assertEqual('--dry-run' in result.stdout.splitlines(), dry == '1')
                self.assertEqual('--packaged-runtime' in result.stdout.splitlines(), packaged == '1')

    def test_update_selects_the_exact_model_converter_packages(self):
        source = (ROOT / "provision/plebian-os-update.sh").read_text()
        function = re.search(r"^refresh_os_dependencies\(\) \{.*?^\}",
                             source, re.M | re.S).group()
        with tempfile.TemporaryDirectory() as td:
            helper = Path(td) / "deps"
            helper.write_text("#!/bin/sh\nexec /bin/bash " +
                              shlex.quote(str(ROOT / "provision/install-deps.sh")) +
                              ' --dry-run "$@"\n')
            helper.chmod(0o755)
            sudo = Path(td) / "sudo"
            sudo.write_text('#!/bin/sh\nexec "$@"\n')
            sudo.chmod(0o755)
            function = function.replace("$PLEBIAN_OS_SBINDIR/plebian-os-install-deps",
                                        str(helper))
            qt = Path(td) / "qt-runtime"
            qt.write_text("#!/bin/sh\nprintf '%s\\n' \"qt-runtime $*\"\n")
            qt.chmod(0o755)
            function = function.replace("$PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime", str(qt))
            # Release mode classifies apt sources before the dry run. Point it
            # at a Debian fixture so the host's own sources are not read.
            suite = subprocess.run(
                ["bash", "-c",
                 '. /etc/os-release 2>/dev/null; printf %s "${VERSION_CODENAME:-trixie}"'],
                text=True, capture_output=True, check=True,
            ).stdout
            apt = Path(td) / "apt"
            (apt / "sources.list.d").mkdir(parents=True)
            (apt / "sources.list").write_text("")
            (apt / "sources.list.d" / "debian.sources").write_text(
                "Types: deb\n"
                "URIs: https://deb.debian.org/debian\n"
                f"Suites: {suite} {suite}-updates\n"
                "Components: main\n"
                "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg\n"
                "\n"
                "Types: deb\n"
                "URIs: https://security.debian.org/debian-security\n"
                f"Suites: {suite}-security\n"
                "Components: main\n"
                "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg\n"
            )
            env = {"PATH": td + ":/usr/bin:/bin", "LC_ALL": "C",
                   "PLEBIAN_OS_RELEASE_MODE": "1", "PLEBIAN_OS_INSTALL_UV": "0",
                   "PLEBIAN_OS_UV_VERSION": "", "PLEBIAN_OS_UV_INSTALLER_SHA256": "",
                   "PLEBIAN_OS_UV_INSTALLER_MAX_BYTES": "",
                   "PLEBIAN_OS_APT_SOURCES_ROOT": str(apt),
                   "PLEBIAN_OS_APT_CODENAME": suite}
            result = subprocess.run(
                ["bash", "-euc",
                 "log() { :; }\n"
                 "die() { exit 1; }\n"
                 # The extracted function calls the shield. The shield is not
                 # part of that function; run its command in this shell.
                 "run_package_step_in_its_own_session() { \"$@\"; }\n" +
                 function + "\nrefresh_os_dependencies"],
                env=env, text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("qt-runtime --verify", result.stdout)
            for package in VULKAN_TTS_CONVERTER_PACKAGES:
                self.assertIn(package, result.stdout)
            for package in VULKAN_TTS_BUILD_PACKAGES:
                self.assertNotIn(package, result.stdout)

    def test_dependency_cli_refuses_unknown_options(self):
        result = subprocess.run(
            ["bash", str(ROOT / "provision" / "install-deps.sh"),
             "--not-a-real-option"],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("usage:", result.stderr)

    def test_fingerprint_daemon_is_on_both_paths_without_the_pam_module(self):
        for packages in (preseed_packages(), install_deps_packages()):
            names = package_names(packages)
            self.assertIn("fprintd", names)
            self.assertNotIn("libpam-fprintd", names)

    def test_preseed_and_install_deps_package_sets_match(self):
        checkout = package_names(install_deps_packages())
        disc = package_names(preseed_packages())
        toolchain = package_names(install_deps_packages("build toolchain"))
        omitted = toolchain | BUILD_PACKAGES_OUTSIDE_TOOLCHAIN
        self.assertLessEqual(omitted, checkout)
        self.assertEqual(disc, checkout - omitted)

    def test_runtime_libraries_and_system_tools_stay_on_both_paths(self):
        required = {"libfluidsynth3", "libgomp1", "libgfortran5", "libquadmath0",
                    "wget", "openssh-client", "file", "e2fsprogs", "parted", "gparted"}
        for packages in (preseed_packages(), install_deps_packages()):
            self.assertLessEqual(required, package_names(packages))

    def test_browser_classification_matches_the_installer_decision(self):
        for packages in (install_deps_packages(), preseed_packages()):
            self.assertLessEqual(BASE_BROWSER_PACKAGES, packages)
            self.assertTrue(LAZY_BROWSER_PACKAGES.isdisjoint(packages))

    def test_desktop_screenshot_tool_is_on_both_paths(self):
        self.assertLessEqual(DESKTOP_SCREENSHOT_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(DESKTOP_SCREENSHOT_PACKAGES,
                             preseed_packages())

    def test_clipboard_manager_is_on_both_paths(self):
        # A fresh install that took the preseed path and one that ran
        # install-deps must both end up able to keep a selection alive; a
        # clipboard that works only on one of the two install routes is worse
        # than one that works on neither, because it is not reproducible.
        self.assertLessEqual(CLIPBOARD_PACKAGES, install_deps_packages())
        self.assertLessEqual(CLIPBOARD_PACKAGES, preseed_packages())

    def test_desktop_services_do_not_depend_on_recommends(self):
        for packages in (install_deps_packages(), preseed_packages()):
            self.assertLessEqual(DESKTOP_SERVICE_PACKAGES, packages)

    def test_shell_linter_is_on_both_paths(self):
        # shellcheck is a default from 0.2.2 RC3 onward, so local checks match CI.
        self.assertIn("shellcheck", install_deps_packages())
        self.assertIn("shellcheck", preseed_packages())

    def test_colour_temperature_tool_is_on_both_paths(self):
        # redshift is a default from 0.2.3 RC9 onward (owner, 2026-11-13). The
        # updater runs the same install-deps, so upgrades get it too.
        self.assertIn("redshift", install_deps_packages())
        self.assertIn("redshift", preseed_packages())
        plan = subprocess.run(
            ["bash", str(ROOT / "provision" / "install-deps.sh"), "--dry-run"],
            check=True, capture_output=True, text=True, timeout=30).stdout
        installs = [line.split() for line in plan.splitlines()
                    if "apt-get install " in line]
        self.assertTrue(any("redshift" in command for command in installs))

    def test_process_viewer_is_on_both_paths(self):
        # htop is a default from 0.2.2 RC3 onward (owner, 2026-09-29).
        self.assertIn("htop", install_deps_packages())
        self.assertIn("htop", preseed_packages())

    def test_system_call_tracer_is_on_both_paths(self):
        # strace is a default from 0.2.2 RC3 onward (owner, 2026-09-29).
        self.assertIn("strace", install_deps_packages())
        self.assertIn("strace", preseed_packages())

    def test_x_automation_tool_is_on_both_paths(self):
        # xdotool is a default from 0.2.2 RC2 onward; scripts may rely on it
        # whichever install route produced the machine.
        self.assertIn("xdotool", install_deps_packages())
        self.assertIn("xdotool", preseed_packages())

    def test_f115_excluded_engines_are_not_explicit_base_packages(self):
        self.assertTrue(
            F115_EXCLUDED_BASE_PACKAGES.isdisjoint(install_deps_packages())
        )
        self.assertTrue(
            F115_EXCLUDED_BASE_PACKAGES.isdisjoint(preseed_packages())
        )

    def test_the_engines_terminal_type_is_in_the_system_database(self):
        self.assertLessEqual(TERMINFO_PACKAGES, install_deps_packages())

    def test_nested_wayland_bridge_is_deferred_to_first_use(self):
        self.assertTrue(NESTED_WAYLAND_PACKAGES.isdisjoint(install_deps_packages()))
        self.assertTrue(NESTED_WAYLAND_PACKAGES.isdisjoint(preseed_packages()))
        setup = (ROOT / "provision" / "plebian-os-waydroid-setup").read_text()
        self.assertIn('"${VALUES[WAYDROID_WESTON_VERSION]}"', setup)
        self.assertIn("weston_request=(weston)", setup)

    def test_security_updates_are_installed_on_both_paths(self):
        self.assertIn("unattended-upgrades", preseed_packages())
        self.assertIn("unattended-upgrades", install_deps_packages())

    def test_exact_debian_versions_are_release_floors(self):
        deps = ROOT / "provision" / "install-deps.sh"
        result = subprocess.run(
            ["bash", str(deps), "--dry-run"],
            text=True,
            capture_output=True,
            check=False,
            env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                 "LC_ALL": "C"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        sandbox = [line for line in result.stdout.splitlines()
                   if "+ apt-get install" in line and "bubblewrap" in line]
        self.assertEqual(len(sandbox), 1, result.stdout)
        self.assertIn("bubblewrap libseccomp2", sandbox[0])
        self.assertNotIn("=", sandbox[0])
        self.assertIn("+ require bubblewrap >= 0.11.0-2+deb13u1", result.stdout)
        self.assertIn("+ require libseccomp2 >= 2.6.0-2", result.stdout)
        source = deps.read_text()
        self.assertIn("dpkg --compare-versions", source)
        self.assertIn("DPkg::Lock::Timeout=600", source)

    def test_release_floors_are_enforced_by_a_real_install_run(self):
        dpkg = shutil.which("dpkg")
        real_id = shutil.which("id")
        if dpkg is None or real_id is None:
            self.skipTest("dpkg --compare-versions is required")
        deps = ROOT / "provision" / "install-deps.sh"
        cases = (
            ("below", {"bubblewrap": "0.11.0-2", "libseccomp2": "2.6.0-2"}, 1),
            ("at", {"bubblewrap": "0.11.0-2+deb13u1", "libseccomp2": "2.6.0-2"}, 0),
            ("above", {"bubblewrap": "0.11.0-2+deb13u2", "libseccomp2": "2.6.1-1"}, 0),
            ("absent", {"libseccomp2": "2.6.0-2"}, 1),
            # A multiarch host (i386 enabled, e.g. for Steam) has one record per
            # architecture; every one must meet the floor.
            ("multiarch at", {"bubblewrap": ("0.11.0-2+deb13u1", "0.11.0-2+deb13u1"),
                              "libseccomp2": "2.6.0-2"}, 0),
            ("multiarch one below", {"bubblewrap": ("0.11.0-2+deb13u1", "0.11.0-2"),
                                     "libseccomp2": "2.6.0-2"}, 1),
        )
        # Every other default group's floors are met exactly, so only the
        # F100 sandbox floors vary between the cases. They are read from the
        # script: a floor added to a default group later must not turn this
        # test's "at" and "above" cases into a missing-package failure.
        other_floors = {}
        for group in re.findall(r'^\s*"[^"|]+\|([^"]*)"', deps.read_text(), re.M):
            for token in group.split():
                name, sep, version = token.partition("=")
                if sep and name not in ("bubblewrap", "libseccomp2"):
                    other_floors[name] = version
        self.assertIn("libonnxruntime1.21", other_floors)
        for label, versions, expected in cases:
            versions = {**other_floors, **versions}
            with self.subTest(label), tempfile.TemporaryDirectory() as td:
                base = Path(td)
                bindir = base / "bin"
                bindir.mkdir()
                log = base / "apt.log"
                # Like dpkg-query, print one record per installed architecture,
                # each followed by whatever the -f format ends with.
                installed = "".join(
                    f"  {name}) for v in {' '.join(shlex.quote(v) for v in ((version,) if isinstance(version, str) else version))}; "
                    f"do printf \"install ok installed\\t%s$end\" \"$v\"; done ;;\n"
                    for name, version in versions.items()
                )
                stubs = {
                    # The script only believes it is root; nothing is installed.
                    "id": f'#!/bin/sh\n[ "${{1:-}}" != -u ] || {{ echo 0; exit 0; }}\n'
                          f'exec {real_id} "$@"\n',
                    "apt-get": f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> {str(log)!r}\n",
                    "dpkg-query": "#!/bin/sh\nend=''\n"
                                  "case \"$*\" in *'\\n'*) end='\\n' ;; esac\n"
                                  "for package; do :; done\n"
                                  f'case "$package" in\n{installed}  *) exit 1 ;;\nesac\n',
                    "dpkg": f'#!/bin/sh\n[ "${{1:-}}" = --compare-versions ] || exit 2\n'
                            f'exec {dpkg} "$@"\n',
                }
                for name, text in stubs.items():
                    (bindir / name).write_text(text)
                    (bindir / name).chmod(0o755)
                result = subprocess.run(
                    ["bash", str(deps)],
                    text=True,
                    capture_output=True,
                    check=False,
                    env={"PATH": f"{bindir}:{os.environ.get('PATH', '/usr/bin:/bin')}",
                         "HOME": td, "LC_ALL": "C"},
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                calls = log.read_text().splitlines()
                self.assertEqual(calls[0], "-o DPkg::Lock::Timeout=600 update -y")
                for call in calls[1:]:
                    self.assertTrue(call.startswith(
                        "-o DPkg::Lock::Timeout=600 install -y --no-install-recommends "), call)
                self.assertIn("-o DPkg::Lock::Timeout=600 install -y --no-install-recommends "
                              "bubblewrap libseccomp2", calls)
                if expected:
                    self.assertIn("GROUP FAILED: F100 sandbox runtime (bubblewrap is below "
                                  "the release floor 0.11.0-2+deb13u1)", result.stderr)
                else:
                    self.assertNotIn("GROUP FAILED", result.stderr)

    def test_application_build_prerequisites_stay_out_of_pkgsel(self):
        checkout = package_names(install_deps_packages())
        disc = package_names(preseed_packages())
        for feature, required in (
            ("local builds", LOCAL_BUILD_PREREQUISITE_PACKAGES),
            ("Playalong", PLAYALONG_BUILD_PACKAGES),
            ("PDF viewer", PDF_VIEWER_BUILD_PACKAGES),
            ("NVR", NVR_BUILD_PACKAGES),
            ("IceWM", ICEWM_BUILD_PACKAGES),
        ):
            with self.subTest(feature=feature):
                self.assertLessEqual(required, checkout)
                self.assertEqual(required & disc, set())

    def test_playalong_runtime_is_on_both_paths(self):
        for packages in (preseed_packages(), install_deps_packages()):
            self.assertLessEqual(PLAYALONG_RUNTIME_PACKAGES, package_names(packages))

    def test_f100_sandbox_versions_are_explicit_on_both_paths(self):
        self.assertLessEqual(F100_SANDBOX_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(F100_SANDBOX_PACKAGES, preseed_packages())

    def test_pdf_runtime_remains_available_independently_of_uv(self):
        self.assertLessEqual(PDF_RUNTIME_PREREQUISITE_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(PDF_RUNTIME_PREREQUISITE_PACKAGES,
                             preseed_packages())
        install = (ROOT / "provision" / "install-deps.sh").read_text()
        self.assertIn("python3-venv runtimes remain available", install)

    def test_default_pdf_viewer_is_installed_on_both_paths(self):
        self.assertLessEqual(DEFAULT_PDF_VIEWER_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(DEFAULT_PDF_VIEWER_PACKAGES,
                             preseed_packages())

    def test_default_image_viewer_is_installed_on_both_paths(self):
        self.assertLessEqual(DEFAULT_IMAGE_VIEWER_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(DEFAULT_IMAGE_VIEWER_PACKAGES,
                             preseed_packages())

    def test_pdf_page_ocr_is_installed_on_both_paths(self):
        self.assertLessEqual(PDF_PAGE_OCR_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(PDF_PAGE_OCR_PACKAGES,
                             preseed_packages())

    def test_f101_native_runtime_on_both_paths_and_headers_in_checkout(self):
        runtime = {
            "libonnxruntime1.21=1.21.0+dfsg-1",
            "libsamplerate0=0.2.2-4+b2",
            "libssl3t64=3.5.6-1~deb13u2",
        }
        headers = {"libonnxruntime-dev=1.21.0+dfsg-1", "libsamplerate0-dev=0.2.2-4+b2", "libssl-dev"}
        disc = preseed_packages()
        self.assertLessEqual(runtime | headers, install_deps_packages())
        self.assertLessEqual(runtime, disc)
        self.assertEqual(package_names(headers) & package_names(disc), set())
        # These are ordinary native packages, never converter/model payloads.
        for item in runtime | headers:
            self.assertNotIn("python3-onnxruntime", item)

    def test_021_compression_prerequisites_are_on_both_paths(self):
        self.assertLessEqual(COMPRESSION_PREREQUISITE_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(COMPRESSION_PREREQUISITE_PACKAGES,
                             preseed_packages())

    def test_021_hardware_discovery_is_on_both_paths(self):
        self.assertLessEqual(HARDWARE_DISCOVERY_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(HARDWARE_DISCOVERY_PACKAGES,
                             preseed_packages())

    def test_021_performance_qualification_tool_is_on_both_paths(self):
        self.assertLessEqual(PERFORMANCE_QUALIFICATION_PACKAGES,
                             install_deps_packages())
        self.assertLessEqual(PERFORMANCE_QUALIFICATION_PACKAGES,
                             preseed_packages())

    def test_shell_lesson_prerequisites_are_installed(self):
        self.assertLessEqual(SHELL_LESSON_PREREQ_PACKAGES, install_deps_packages())

    def test_voice_archive_prerequisites_are_installed_on_both_paths(self):
        self.assertLessEqual(
            VOICE_ARCHIVE_PREREQUISITE_PACKAGES,
            install_deps_packages(),
        )
        self.assertLessEqual(
            VOICE_ARCHIVE_PREREQUISITE_PACKAGES,
            preseed_packages(),
        )

    def test_kilix_fork_system_build_dependencies_are_installed(self):
        required = {
            "libpng-dev", "liblcms2-dev", "libcairo2-dev",
            "libharfbuzz-dev", "libssl-dev", "libxxhash-dev",
            "libsimde-dev", "libwayland-dev", "wayland-protocols", "libxres-dev",
        }
        self.assertLessEqual(required, install_deps_packages())

    def test_recommends_policy_matches_across_paths(self):
        # Use the same recommends policy for the runtime packages on both paths.
        install = (ROOT / "provision" / "install-deps.sh").read_text()
        preseed = (ROOT / "preseed" / "preseed.cfg").read_text()
        self.assertIn("--no-install-recommends", install)
        # Debian's base-installer writes the APT policy. pkgsel has no
        # install-recommends question and silently ignores that spelling.
        self.assertIn("base-installer/install-recommends boolean false", preseed)
        self.assertNotIn("pkgsel/install-recommends", preseed)

    def test_recommends_line_not_parsed_as_a_package(self):
        # The recommends directive must sit OUTSIDE the pkgsel/include block, so
        # the drift parser never mistakes it for a package name.
        pkgs = preseed_packages()
        self.assertNotIn("boolean", pkgs)
        self.assertNotIn("base-installer/install-recommends", pkgs)

    def test_pleb_and_kilix_release_packages_stay_inside_the_closure(self):
        """Pleb and Kilix release package lists are inside the install-deps closure.

        Direct names come from DEP_GROUPS. Five more are dependencies of that
        set, recorded from an offline amd64 simulation (empty status,
        --no-install-recommends, no apt-get update). Seat B found the same
        consumer lists covered on arm64; the only arm64 gaps are two DEP_GROUPS
        names, committed here because this host has no arm64 package lists.
        mbrola-us1 is not a closure package and is not a required consumer.
        """
        closure = {token.split("=", 1)[0] for token in install_deps_packages()}
        fixture = ROOT / "tests" / "fixtures" / "release-closure"

        def names(filename):
            rows = []
            for line in (fixture / filename).read_text().splitlines():
                line = line.split("#", 1)[0].strip()
                if line:
                    rows.append(line)
            return rows

        pleb = names("pleb-runtime.txt")
        kilix = names("kilix-debian.txt")
        dependencies = set(names("closure-dependencies.txt"))
        arm64_gaps = set(names("arm64-no-candidate.txt"))
        self.assertEqual(len(pleb), 92)
        self.assertEqual(len(kilix), 42)
        self.assertTrue(arm64_gaps <= closure)
        self.assertTrue(arm64_gaps.isdisjoint(pleb))
        self.assertTrue(arm64_gaps.isdisjoint(kilix))
        self.assertNotIn("mbrola-us1", closure)
        self.assertNotIn("mbrola-us1", pleb)
        self.assertNotIn("mbrola-us1", kilix)
        covered = closure | dependencies
        missing = [name for name in pleb + kilix + ["libjack-dev"] if name not in covered]
        self.assertEqual(missing, [])
        # The dependency fixture is the gap, not a second copy of DEP_GROUPS.
        self.assertTrue(dependencies.isdisjoint(closure))
        # The hand copies are the package lists at the release pins. Skip when
        # the repos are unset so the default suite stays offline. A missing
        # object is also a skip: this check does not fetch.
        pleb_repo = os.environ.get("PLEBIAN_OS_PLEB_REPO", "")
        kilix_repo = os.environ.get("PLEBIAN_OS_KILIX_REPO", "")
        if not pleb_repo or not kilix_repo:
            return
        pins = _release_pins()
        pleb_text = _git_show(pleb_repo, pins["PLEB_REF"], "lib/install.sh")
        kilix_text = _git_show(kilix_repo, pins["KILIX_REF"], "scripts/install-build-deps.sh")
        if pleb_text is None or kilix_text is None:
            return
        self.assertEqual(_pleb_runtime_packages(pleb_text), pleb)
        self.assertEqual(_kilix_debian_packages(kilix_text), kilix)


if __name__ == "__main__":
    unittest.main()
