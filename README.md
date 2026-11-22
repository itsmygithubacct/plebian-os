# Plebian-OS

<p align="center">
  <img src="assets/installer/logo.png" width="160" alt="Plebian-OS angular-P geek logo">
</p>

**A regular Debian install whose desktop is [Pleb](https://github.com/itsmygithubacct/pleb) —
a single screen-filling [Kilix](https://github.com/itsmygithubacct/kilix), with
its clickable chrome visible, as the whole session — in place of XFCE.**

Plebian-OS is stock Debian in every way except the "desktop": where a normal
Debian+XFCE install would give you a panel and a full desktop environment, Plebian-OS logs
you into one screen-filling Kilix (a Tilix-styled kitty fork: clickable pane buttons,
splits, pages, images, and desktop providers that open in Kilix tabs). The
login default is the main Kilix instance with Kilix 95 loaded as its first
page. Its 95 flavor is explicit; Kilix Cap and Kilix TUI are Kilix-pinned optional
desktops, Kilix Land is a Kilix-pinned optional walkable desktop, and Kilix
IceWM provides a conventional window-manager desktop inside Kilix's private X
session. Provisioning adds the selected Pleb and Kilix components to a regular
Debian system using the coordinated source and artifact pins:

```
Debian installer  ─▶  provision the selected stack  ─▶  Pleb session
 (no desktop task)       (Pleb, Kilix and providers)    (visible Kilix chrome)
```

The selected Pleb session supplies account locking and power services,
monitor scaling, device setup controls, and Pleb's user-selected X11 capture
portal. Capture uses PipeWire with WirePlumber's `video-only` profile; PulseAudio
continues to handle audio. The locally built capture transport supplies
descriptor-backed video buffers. Pleb documents bounded Firefox ESR and Chromium
capture evidence, including user consent and Stop sharing. The release notes
record which of these were checked on installed images and physical desktops.

On a fresh offline install, the signed package repository on the disc provides
the Pleb session, graphical login and audio. The installer also sets up the
bundled Paradee runtime. When the Debian archive is unreachable, the desktop
starts and network provisioning stays pending until a connected boot.

## 0.2.3

Plebian-OS 0.2.3 is the current release. The
[0.2.3 release notes](releases/0.2.3-notes.md) give install and upgrade
instructions, the full change list, known issues and what moved to 0.2.4.
In brief:

- **Kilix Ask** answers with its command grammar until you install the LFM2
  command model (`lfm2-kilix-v5e1-wse-20261106.9`, kilix-needle delivery
  `lfm2-kilix-commands-20261115-v10`). The ISO does not carry it: the first
  interactive `kilix ask` and the model wizard offer the download, and a decline
  is remembered. By the owner's 2026-11-07 determination its custom terms,
  including the commercial-use limitation, are a notice, as with a Debian
  non-free package: they are shipped with the model, and installation records a
  notice receipt that claims no agreement. The terms are not waived. A machine
  that already has delivery `lfm2-kilix-commands-20261106-v9` installed keeps the
  model: the upgrade installs v10 from those files with no download. That step
  runs unattended and shows nothing; it records the same notice receipt only
  where the v9 receipt covers it, and prints where the installed terms are. If
  anything is missing or differs, or the disk, receipt store or installer
  refuses, nothing is installed and the upgrade continues
  (see [UPGRADING.md](UPGRADING.md)). See the
  [command-model selection](releases/0.2.3-command-model.json).
- **Help** uses **kilix-qwen-sft1-2b**. Ask everyday questions about using
  Kilix and Plebian-OS and receive a command, a brief explanation and related
  documentation links:

  ```sh
  kilix help-setup
  kilix help-answer "How do I list panes?"
  ```

  Setup explicitly downloads about 4.6 GB of model files plus the CPU runtime,
  after checking memory and storage. A GPU is not required. For documentation
  passages without model setup, use `kilix help-search "How do I list panes?"`.
  Help does not inspect live machine state or execute its suggested commands.
  See the [Help setup and troubleshooting guide](https://github.com/itsmygithubacct/kilix/blob/6b6dbda8d75fe787b6e3bdfaac597980251fd03c/docs/help/answers.md).
  The Help selection record pins source `4abc52e9236899a05738807d32a3431270b6a3c2`
  and the published adapter release `kilix-qwen-sft1-2b`.
- The image ships Paradee 8M as the system voice, the slim Neuronte v2
  renderer, Basic Pitch, Demucs and PDF Conversion's page OCR models, plus the
  nine-model default bundle.
- The first desktop login asks which desktop to use, and then whether to turn
  on an SSH server (off unless you choose it). Later,
  `sudo plebian-os-ssh-server enable`, `disable` and `status` change and
  report it:
  - enable refuses while any account still has the 0.2.0 starter password,
    names those accounts, and says to change them (`passwd`, or
    `sudo passwd NAME`);
  - every run ends by printing the real state, as `status` does;
  - a failed enable turns SSH off again;
  - a half-installed openssh-server is held off, so a later
    `dpkg --configure -a` does not start it;
  - disable also masks the extra sockets systemd binds for SSH;
  - Kilix 95's Start ▸ System ▸ Remote login (SSH) asks before sudo.
- Release installs and updates install release packages through a private,
  Debian-only apt configuration. Operator apt sources such as NVIDIA CUDA, and
  their pins, `/etc/apt/apt.conf` and `apt.conf.d` snippets, do not apply to
  release packages, and packages installed from them are never removed. A
  proxy set in apt.conf, including an authenticated one, is carried after its
  value is checked and is never printed; a `Proxy-Auto-Detect` program is
  never run. If the Debian archive cannot be reached, a release install or
  update stops instead of using stale package lists. Plebian-OS's own Qt pin is kept,
  and the Qt runtime is verified after the dependency step. In release mode,
  Pleb and Kilix refuse a missing package by name instead of using the system
  apt (a held package counts as installed); the message says what to do
  ("run 'plebian-os-update --revalidate-current' to reinstall this release's
  packages; if it is still missing, report it").
- Machines on a 0.2.3 release candidate move to the final once with
  `pleb update --to 0.2.3`; see [UPGRADING.md](UPGRADING.md).

The selected binary artifacts target **AMD64**. ARM64 support is under
development; architecture checks in the Qt, media, converter and other runtime
paths must pass with matching artifacts before an ARM64 upgrade is supported.
Native ARM64 Qt, MPV and inference runtime candidates are now published for
review and isolated testing. They do not select an ARM64 release or enable an
ARM64 upgrade; the [release notes](releases/0.2.2-notes.md) record their scope.
The Waydroid application is provisioned from its exact selected revision into
root-owned managed paths, with source and provenance records and transactional
upgrade/rollback coverage. The shared Content catalog exposes its single-instance
Android entry. The separate checksummed first-use helper installs the Android
runtime only on explicit request; OS provisioning does not download Android
images. Fresh amd64 installs and updates both stage that root-owned helper
under `/usr/lib/plebian-os/waydroid/`; Waydroid itself is installed only on
demand. The selected first-use runtime closure supports AMD64 only.

The dependency manifest supplies
the same compression providers, read-only hardware-discovery tools, and
`linux-perf` qualification package to the preseed and standalone provisioning
paths. Their manifest parity is covered by repository tests. The image includes
the Vulkan loader and Mesa ICDs for the installed Ollama runtime;
`--vulkan-nouveau` remains the opt-in that adds Nouveau firmware. The pinned
ggml Vulkan backend ignores CPU Vulkan devices during default device selection,
so a machine without a hardware GPU uses Ollama's CPU backend. Combining a
Vulkan mode with `--qualification` adds `vulkaninfo`.

On 0.2.4, open **Model Setup → Audio / EnCodec** or open a
`.kenc` track in Media Player to set up its model. The prompt shows the model
download and the one-time shared converter download. Choose **Later** to
defer. On amd64 the converter downloads 239,108,136 bytes and serves both the
24 kHz mono and 48 kHz stereo profiles. Setup asks for the model licence and
administrator authorization before installing the converter. Prepared models
play offline. To start setup in a terminal, run
`kilix models install encodec-24khz-stateful` or
`kilix models install encodec-48khz-frame`.

Pocket TTS conversion and its persistent Vulkan runtime are separate explicit
opt-ins. The image ships neither model weights nor generated GGUF files.
Prepare their exact Debian prerequisites and install the two source closures
with:

```sh
sudo plebian-os-install-deps --vulkan-tts
sudo plebian-os-install-ollama-converter
sudo plebian-os-install-kilix-vulkan-tts
```

On Nouveau, combine `--vulkan-tts` with `--vulkan-nouveau` so the firmware
closure is present too. The dependency command selects the common Vulkan
runtime, six direct Pocket-converter pins, and the two Vulkan build pins. The
converter installer verifies one immutable llama.cpp archive, extracts a
1.6 MiB Pocket-only source tree, retains its MIT license and modification
notice, and installs a fixed offline wrapper. The measured Debian converter
closure is roughly 150 MiB to download and 0.8 GiB installed. Those Python
packages are needed only for local conversion and are not automatically
removed because another local application may share them.

The runtime installer fetches the same 36,889,653-byte source archive, builds
locally with two jobs, and admits only an independently reproduced exact
66,532,472-byte runtime closure. It needs at least 1 GiB of temporary free
space; its source archive and build tree are discarded after atomic
installation. `--archive PATH` lets both installers reuse an already downloaded
exact archive. A first request may also spend substantial time compiling the
Vulkan shader cache. None of these commands runs during provisioning,
qualification, preseed, or a plain Vulkan install. These closures are optional
source installs, not accepted release schemas or model-publication
authorization.

Plebian-OS 0.2.2 and 0.2.3 carry the approved Ollama 0.32.14 CPU + Vulkan runtime in
the ISO as a deterministic 20,689,764-byte offline archive. Provisioning checks
its release-manifest size and SHA-256, extracts its confined 107-file/10-link
closure, installs the notices under `/usr/share/doc/ollama-runtime/notices`,
publishes the OS-owned `RELEASE-DISPOSITION` beside the carrier's
`BUILD-CLOSURE` (source: `provision/ollama/RELEASE-DISPOSITION`), and enables `plebian-os-ollama.service` on `127.0.0.1:11434`. The service runs
as the `ollama` system account with model state under `/var/lib/ollama`; the
`ollama` client is available on `PATH` for the first-use model wizard.

The Ollama runtime carries no model weights, and provisioning downloads no
Ollama model. The wizard downloads a selected model only after its per-model
licence step. (The image does carry the default speech, voice and page-OCR
models listed in the release notes.) The service
sets `OLLAMA_NO_CLOUD=1` to disable Ollama cloud features and prevent registry
identity creation; ordinary local model pulls remain available. Debian's
Vulkan loader and Mesa driver copyright notices come from their Debian packages.

The separate `kilix-ollama` app is not installed or launched by default. Its
TCP mode can claim the same loopback port if manually enabled, so its TCP
candidate must retain network-namespace isolation when the system service owns
port 11434.

The installer still accepts an exact local closure through
`plebian-os-install-kilix-ollama-runtime --closure PATH`; the ISO provisioning
path instead uses the pinned offline carrier. `--vulkan-nouveau` adds optional
firmware, while firmware is not required for the base runtime.

Release reproduction starts from that release's immutable tag, checksummed
manifest and published notes. Development source is not a supported installed
upgrade destination. Upgrade paths and preservation requirements are defined
in [UPGRADING.md](UPGRADING.md).

## Watch the series

https://github.com/user-attachments/assets/af5c8cf1-f336-42c2-bbec-e78fdc9ce64d

**[Kilix, Pleb, and Plebian-OS: A Desktop Built Inside a Terminal](https://github.com/itsmygithubacct/plebian-os/releases/download/media-v1/kilix-pleb-plebian-os-complete.mp4)**
— a ten-part tour of the whole stack: the terminal, the login session, the four desktop
providers, the shared libraries, and the OS lifecycle (1920×1080, 31m22s, 134 MB, chaptered;
published as a [media release](https://github.com/itsmygithubacct/plebian-os/releases/tag/media-v1)
so a clone stays small). Also playing at [plebian-os.com](https://plebian-os.com/#watch).
Part one plays above, every part plays below, and the table links every part's full-quality file.

| # | Part | Covers |
|---|---|---|
| 01 | [The Machine Whose Desktop Is Kilix](https://github.com/itsmygithubacct/plebian-os/releases/download/media-v1/01-machine-whose-desktop-is-kilix.mp4) | the machine and the three-project boundary |
| 02 | [Kilix: Pages, Panes, and Clickable Chrome](https://github.com/itsmygithubacct/kilix/releases/download/media-v1/02-kilix-pages-panes-and-chrome.mp4) | the daily workspace: pages, panes, clickable chrome |
| 03 | [Pleb: Turning Kilix into a Login Session](https://github.com/itsmygithubacct/pleb/releases/download/media-v1/03-pleb-login-session.mp4) | why Pleb is separate from Kilix |
| 04 | [How Applications Stay Inside Kilix](https://github.com/itsmygithubacct/kilix/releases/download/media-v1/04-applications-inside-kilix.mp4) | the containment and process model |
| 05 | [Desktop One: Kilix 95 and XP](https://github.com/itsmygithubacct/kilix-95/releases/download/media-v1/05-kilix-95-and-xp.mp4) | the release-default provider, complete tour |
| 06 | [Desktop Two: Kilix Cap](https://github.com/itsmygithubacct/kilix-cap/releases/download/media-v1/06-kilix-cap.mp4) | spatial launchers and safe host interaction |
| 07 | [Desktop Three: Kilix TUI](https://github.com/itsmygithubacct/kilix-tui-utils/releases/download/media-v1/07-kilix-tui.mp4) | a desktop that stays terminal-native |
| 08 | [Desktop Four: Kilix Land](https://github.com/itsmygithubacct/kilix-land-desktop/releases/download/media-v1/08-kilix-land.mp4) | the walkable provider: state, data/command separation |
| 09 | [Shared Libraries and the Application Ecosystem](https://github.com/itsmygithubacct/plebian-os/releases/download/media-v1/09-libraries-and-apps.mp4) | the reusable boundaries behind the visible behavior |
| 10 | [Plebian-OS: Installation, Updates, and the Complete System](https://github.com/itsmygithubacct/plebian-os/releases/download/media-v1/10-plebian-os-lifecycle.mp4) | install, updates, provenance, rollback, scope |

Parts two–eight are media releases on the repos they cover. Inline players for the parts
over GitHub's attachment limit (four, five, six, nine, ten) are 720p previews — the table
links are full quality.

**Part two — Kilix: pages, panes, and clickable chrome:**

https://github.com/user-attachments/assets/b4d35ed1-4eb3-4184-92f3-34b50cc385bf

**Part three — Pleb: turning Kilix into a login session:**

https://github.com/user-attachments/assets/c7fb031d-92be-4683-9730-106e65f71a70

**Part four — how applications stay inside Kilix** (720p preview):

https://github.com/user-attachments/assets/4cdd423e-4958-477d-8a85-b78049c46610

**Part five — Desktop One: Kilix 95 and XP** (720p preview):

https://github.com/user-attachments/assets/fe477615-845b-4d53-b568-e1eca849a8d8

**Part six — Desktop Two: Kilix Cap** (720p preview):

https://github.com/user-attachments/assets/473b28b3-2e7a-4062-83b0-06c3a349112e

**Part seven — Desktop Three: Kilix TUI:**

https://github.com/user-attachments/assets/be594a53-03b3-466f-8d8e-f1687c92ca0e

**Part eight — Desktop Four: Kilix Land:**

https://github.com/user-attachments/assets/66a1619d-0b16-4d7f-b4c9-8f860546f263

**Part nine — shared libraries and the application ecosystem** (720p preview):

https://github.com/user-attachments/assets/1e7281ce-c027-4e77-be1e-db050103cf71

**Part ten — Plebian-OS: installation, updates, and the complete system** (720p preview):

https://github.com/user-attachments/assets/4c3f0796-6023-41ad-975e-853ade4125af

## How it works

1. **Install** — an ordinary Debian 13 (trixie) install. The only differences
   from a default install are that no desktop-environment task is selected and a
   thin graphical base (Xorg + LightDM) plus `git`/`curl`/`tar` are included.
   Either preseed it with [`preseed/preseed.cfg`](preseed/preseed.cfg) (see the
   ISO recipe below) or install plain Debian and run [`bootstrap.sh`](bootstrap.sh).
2. **First boot** — `plebian-os-firstboot.service` runs
   [`provision/plebian-os-provision.sh`](provision/plebian-os-provision.sh) once,
   after the network is up. It:
   - apt-installs the runtime deps (Xorg, LightDM, GL, fonts, tmux,
     NetworkManager's `nmtui`, the `pulsemixer` volume control, the Evince PDF
     viewer, and the Poppler/GLib/Cairo headers for Kilix's native PDF viewer);
   - creates the shared source root `~/.local/gpu_terminal/sources`, clones/pins the
     Plebian-OS source at `~/.local/gpu_terminal/sources/plebian-os`, and clones `pleb` beside
     it at `~/.local/gpu_terminal/sources/pleb`;
   - runs a Plebian-OS-managed `pleb install`, which clones `kilix` into
     `~/.local/gpu_terminal/sources/kilix`, optionally places Kilix-95 beside it, and sets up
     the selected `kilix desktop` provider, fetches a prebuilt kitty engine, and
     registers **Pleb** as a LightDM session;
   - initializes the Kilix source submodule, installs/upgrades Go when needed,
     builds the clickable-chrome fork, and verifies Kilix uses that fork engine;
   - initializes the shared clickable-chrome settings at
     `~/.local/gpu_terminal/settings.conf` and installs `kilix-settings` on
     `PATH`, then verifies that session logging came up enabled;
   - installs Kilix’s pinned `kilix-tui-utils` checkout, including the Kilix TUI
     desktop and the unified terminal utilities;
   - initializes and builds Kilix's pinned persistent PTY broker, making
     `kilix pty` and the Kilix-95 **PTY Sessions** Start-menu entry ready on the
     first boot;
   - installs Kilix's pinned `tmux-tui`/`tmux-cli` source closure and publishes
     Tmux Manager plus tmux-cli's `tb.py` as the `tb` command on `PATH`;
   - seeds the owner's `~/.bash_aliases` with a `tb` alias for that same
     installed `tb.py` under `~/.local/bin`, skipping it with a note when `tb`
     already resolves to an existing command, alias, or function;
   - seeds that same file with an `ask` alias for `kilix ask` (0.2.3 rc5 and
     onward), skipping it with a note when `ask` already resolves to an
     existing command, alias, or function.
     Both `ask what version is kilix?` and `ask "what version is kilix?"`
     work; ordinary shell quoting still applies to shell operators and wildcards;
   - installs and executes Kilix Voice's read-aloud tools; release 0.1.7 also
     installs the URL/SHA-256-pinned Vosk library and small US-English model,
     preserves their Apache-2.0 license and source provenance, and rejects
     firstboot unless the offline dictation diagnostic reports ready;
   - installs the Plebian-OS wallpaper at a stable system path and selects it
     only in Pleb's persisted desktop state (existing Pleb state is preserved,
     while standalone Kilix-95 retains its XP wallpaper);
   - selects that same branded asset for the LightDM GTK greeter and disables
     per-user greeter backgrounds, including before firstboot succeeds;
   - validates and installs the artwork attribution and GPL version 2 text under
     `/usr/share/plebian-os/notices/`, preserving their relative link;
   - installs Pleb's update recovery guide under
     `/usr/local/share/doc/pleb/` so Kilix-95 can open it from Help;
   - pins Pleb as the default session (and, with `--kiosk`, enables autologin);
   - marks itself done and disables the service.
3. **Every boot after** — LightDM → Pleb → screen-filling Kilix with its page
   and pane chrome visible. Log out to return to
   the greeter. `Ctrl+Alt+F2` is always a plain text console.

**GUI apps** — ordinary graphical commands (`chromium`, `firefox-esr`,
`evince`, `feh`, …) are
routed through `kilix run`, so their windows remain controlled inside Kilix
tabs and panes. The session still runs a deliberately bare **Openbox** safety
net underneath Kilix — one desktop, no panel, no root menu, no launcher keys —
for unavoidable native dialogs and an explicit native-window opt-out.

**`kilix run <app>`** is the explicit spelling: the app gets a private X server
and streams into a Kilix tab, tiling like any terminal program. Plebian-OS
persists `KILIX_RUN_ALIASES=1`; Kilix combines common Debian GUI commands with
visible, non-terminal entries in the installed XDG application catalogue. Set
the policy to `0` for native Openbox windows, extend it with
`KILIX_RUN_ALIAS_APPS="gimp mpv"`, or exempt a command with
`KILIX_RUN_ALIAS_EXCLUDE_APPS="gimp"`.

**Updating later** — refresh the whole stack with **`plebian-os-update`**. It
first resolves the highest published stable Plebian-OS release, runs that target
tag's own closure selector, and relaunches the newly installed updater. It then
pulls `~/.local/gpu_terminal/sources/pleb`, re-runs `pleb install`, and delegates
the Kilix, submodule, engine, and optional desktop-provider update to
`pleb update --no-restart`.
It **also refreshes the Plebian-OS layer itself** as one validated, rollback-safe
transaction (provisioner, dependency installer, closure selector, unit, helpers,
version, branded wallpaper, and artwork notices) from a `plebian-os` checkout, so OS-layer fixes reach
installed systems too — pinned
by `PLEBIAN_OS_REF` and disablable with
`PLEBIAN_OS_SELF_UPDATE=0`. The selected `/etc/pleb/closure.env` pins `PLEB_REF`,
`KILIX_REF`, `KILIX95_REF`, and `PLEBIAN_OS_REF`. Those exact refs remain the
authority within the selected release instead of drifting to branch heads. The
target selector validates the complete closure, fetches every exact component
commit, reports each component's ancestry direction, and moves every
release-controlled pin at once while leaving operator choices alone. It also
installs the exact target selector and updater as part of that same recoverable
selection. Use `--revalidate-current` only when you explicitly need to refresh
the already-selected release without hopping. See [UPGRADING.md](UPGRADING.md)
for the exact contract. Updates are serialized;
participating checkouts with local changes are refused. Before the first change,
the updater snapshots the deployed OS/Pleb files, checkout positions, engine
artifacts, system uv binaries, and final provenance. It reconciles the selected
target dependency policy, including any required uv pin, and rewrites
`packages.list`, `versions.env`, and `apt-sources.list` only after the completed
stack validates. A failure after the OS/dependency refresh, Pleb refresh,
install, component update, or provenance write restores that previous coherent
stack. Packages that appeared during a package step are removed on rollback
when that removes nothing else; packages installed outside those steps,
packages already installed, and Debian package upgrades are kept. An
interrupted update prints `interrupted; rolling back` and records it in the
updater's `update.log`; see [UPGRADING.md](UPGRADING.md) for the details.
When a machine still uses its install snapshot,
the update moves it to live Debian sources only after the stack has committed.
Fresh 0.2.2 installations already use live sources. The OS-layer stage is also
bound to pre-sudo SHA-256 values and revalidated as root before any destination is
replaced. Those values are computed from the desktop user's own checkout, so
they do not protect the stage from another process running as that user during
the update; building and verifying the stage as root is a 0.2.4 follow-up.
Success is reported only after the entire outer transaction commits.
Pass `--restart` to restart the graphical session after a successful update.
Firstboot and manual reprovisioning hold the same target-user Pleb state lock,
so their checkout, engine, and provider mutations cannot race a direct update.
They also snapshot the provisioner-owned OS/Pleb runtime and configuration
outputs before the first such file is rewritten — branding and notices,
installed helpers and launchers, LightDM and session configuration, sudoers
policy, and final provenance — and commit that filesystem transaction only
after provisioning is complete. A failure or
signal restores the previous files, links, modes, and absences. If an
unexpected path makes automatic restoration unsafe, the command exits 70 and
retains the private `/var/lib/plebian-os/provision-rollback.*` tree for manual
inspection rather than deleting the unexpected data.
Downloaded git objects, a newly installed Go toolchain, provisioning's
package-manager additions, and the package additions an update keeps (above)
are intentionally not removed by either rollback; they are additive
and not selected by the restored runtime. Provisioning checkout/build and user
data changes are likewise resumable rather than destructively rewound. During
an update, a checkout created by the failed run is moved into the reported
recovery directory instead of being deleted.

**Upgrade baseline:** install 0.1.7 fresh when moving from any earlier build;
0.1.2 to 0.1.7 is deliberately not an in-place migration. Starting with 0.1.7,
every later release must prove an in-place upgrade from the immediately previous
published release while preserving user data, application state, settings, and
operator choices, with rollback to the prior coherent stack on failure. Direct
skips over a published release require their own explicit acceptance result.
See [UPGRADING.md](UPGRADING.md) for the machine-readable release policy and
operator contract.

Because pleb is the source of truth for "kilix as a session", Plebian-OS is a
thin wrapper around it. A release image installs pleb and kilix from the signed
repository on the disc. A machine without those packages still follows the
checkout. Nothing here forks or vendors kilix/pleb.

## Quick start

**Convert a running Debian (fastest to try):**

For 0.2.3, first obtain the offline release asset
`ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz` (published with 0.2.2 and reused
unchanged by 0.2.3) and keep it on a local disk. The
bootstrap does not download the carrier. Pass its path explicitly; preflight
checks the release manifest and archive before changing packages.

```sh
mkdir -p ~/.local/gpu_terminal/sources
git clone https://github.com/itsmygithubacct/plebian-os ~/.local/gpu_terminal/sources/plebian-os
carrier="$HOME/Downloads/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz"
sudo ~/.local/gpu_terminal/sources/plebian-os/bootstrap.sh --ollama-carrier "$carrier"         # add Pleb alongside your current desktop
sudo ~/.local/gpu_terminal/sources/plebian-os/bootstrap.sh --ollama-carrier "$carrier" --kiosk # …and boot straight into it
# preview without touching anything:
~/.local/gpu_terminal/sources/plebian-os/bootstrap.sh --ollama-carrier "$carrier" --dry-run
```

The provisioner also accepts `PLEBIAN_OS_OLLAMA_CARRIER=/path/to/<asset>`.
When running from a source checkout, it stages that checkout's
`releases/<VERSION>.env` as `ollama-release.env`; if an ISO-staged manifest is
also present, both copies must match byte for byte. The manifest must declare
the exact numeric OS version. For example, a `v0.2.3` source checkout with
`VERSION=0.2.3` requires `releases/0.2.3.env`. A missing or mismatched manifest
stops provisioning before package changes; another release's pins are never
substituted. OS updates deploy this manifest with `VERSION` and restore both
on rollback. Existing 0.2.2 installations may still use their legacy
`0.2.2.env` file when `ollama-release.env` is absent.

Log out, and at the LightDM greeter the session menu now offers **Pleb**.

The Kilix page strip includes a default-off thermometer that reports the
hottest readable sensor in green/yellow/red and opens `kilix-temps` in a new
tab. Firstboot builds and verifies Kilix's exact pinned dashboard and graphics
closure and publishes the command on `PATH`, so this works on a clean OS install
without a developer checkout. The volume control opens `pulsemixer`, with
`alsamixer` as a fallback. It appears immediately left of the network/Wi-Fi
control; Network remains immediately left of the calendar and opens `nmtui`.
Run `kilix-settings` (or `pleb settings`), or use Kilix 95's Settings menu, to
enable **Thermal status** and remove or re-add every top-bar item and pane-title
button. For scripts, use `kilix settings --set temperature=on`. All of those
interfaces use
`~/.local/gpu_terminal/settings.conf` as their single source of truth.

**Session logging is on by default.** Each pane's output is recorded by the PTY
broker to `~/.local/gpu_terminal/kilix/state/transcripts/<session>.log` — one
bounded 8 MiB log per pane, mode `0600`, with kitty graphics payloads replaced
by a byte-count marker so a pixel desktop cannot flood the log. Because the
broker owns the PTY, a detached, recovered, or crashed pane is still recorded,
including whatever it printed on its way out. Only output is captured; typed
input appears solely where the pane echoes it, so hidden password prompts are
not recorded. A pane's log stays plain only while that pane is live. Dead-pane
logs are compressed with `zstd -3` into a 5 GiB recent tier; the oldest are
recompressed losslessly with `zstd -9` into a separate 1 GiB archive tier, and
the oldest archives are pruned once that tier is full. These defaults leave
working headroom on the release-tested 20 GiB disk and can be changed in the
shared settings file or either settings UI.

```sh
kilix transcript                       # list recorded panes, newest first
kilix transcript show <session>        # print one
pleb status                            # current policy + how many logs exist
kilix settings --set transcript=off    # turn recording off
```

The same three controls (on/off, `elide`/`keep` graphics, and a `2M`/`8M`/`32M`/
`128M` per-pane budget) are in `kilix-settings` under **Session logging** and in
Kilix 95's Settings under **Session logs**; all of them write the shared
`~/.local/gpu_terminal/settings.conf`.

The Kilix 95 Start menu includes **Tmux Manager**. It opens in a new tab and
uses the pinned `tmux-tui` plus `tmux-cli` closure installed during firstboot.
Both `tmux-tui` and the `tb` alias are also available directly from a shell.

The same Programs menu includes **PTY Sessions**, a terminal UI for Kilix's
persistent panes. It lists detached sessions first and can attach, refresh, or
terminate one after confirmation; `kilix pty` opens it directly from a shell.

**Build an installer ISO** (the Debian netinst is downloaded + signature/hash
verified for you; needs `xorriso`, GNU `cpio`, `gzip`, `gpgv`, and
`debian-archive-keyring`):

For 0.2.2, set `PLEBIAN_OS_OLLAMA_CARRIER` to the local release asset before
running an ISO-building command. The netinst may be fetched by the builder; the
Ollama carrier is always supplied locally and is never downloaded.

```sh
export PLEBIAN_OS_OLLAMA_CARRIER=/path/to/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz
build/remaster-iso.sh                          # auto-download the netinst, build the ISO
build/remaster-iso.sh my-netinst.iso out.iso   # …or point it at a local netinst
```

When building a development ISO from a published packaging branch, set
`PLEBIAN_OS_REF=$(git rev-parse HEAD)` and `PLEBIAN_OS_REPO` to the repository
that serves that commit. First boot fetches OS helpers from that ref, so they
use the same payload paths as the installer. Export both before running the
remaster. To reuse the Paradee wheels and corresponding espeak-ng source
from existing media, set `PLEBIAN_OS_PARADEE_MEDIA_DIR` to its `plebian-os`
directory. The remaster verifies both against the current locks.

For publishable, version-bound installation media, follow
[`RELEASING.md`](RELEASING.md) rather than copying the newest ISO from an
artifacts directory. Automated VM images are isolated under
`~/.local/gpu_terminal/plebian-os/artifacts/acceptance/`; they auto-install,
erase the target disk, carry the volume label `PLEBIAN-TEST-ERASES-DISK`, and
must never be written to USB or booted on real hardware.

Fresh installations keep the core source checkouts in
`~/.local/gpu_terminal/sources/{plebian-os,pleb,kilix}`, Kilix-95 in
`~/.local/gpu_terminal/sources/kilix-desktops/kilix-95`, and runtime data in
`~/.local/gpu_terminal/{plebian-os,pleb,kilix,kilix-95}`, with shared chrome
preferences in `~/.local/gpu_terminal/settings.conf`. No legacy checkout or
data directories are moved automatically. Build cache, remaster work, session
files, and ordinary ISO artifacts live in
`~/.local/gpu_terminal/plebian-os/{cache,build,session,artifacts}`. The source
checkout stays clean. An explicit ISO output argument is always honored, so a
named release ISO can remain at its deliberate release location. Strict release
builds default to `plebian-os-<version>-amd64.iso`.

Install it like normal Debian; Debian Installer asks for hostname, full name,
username, and a concealed password twice. The normal image contains no shared
identity or known credential, keeps root login disabled, and ships no SSH
server. First boot records the account selected by the installer, pulls the
coordinated stack, and comes up as Pleb.

Automated VM/CI media is a separate, non-publishable profile. It requires an
explicit username and hostname plus either a crypt hash or password supplied
through an owner-only mode-0600 file. The acceptance harness can instead
generate a one-time password internally; it never prints or exports the secret
and expires it after verification. The old `IMAGE_PASSWORD`,
`RANDOM_PASSWORD`, and plaintext `--password` interfaces are rejected.

The remaster brands the shared BIOS/UEFI splash, every normal and accessible
GRUB theme, the BIOS menu title, and both graphical-installer banners from
[`assets/installer/`](assets/installer/). Menu text renders the resolved
Plebian-OS release version at build time; versions are deliberately not baked
into the artwork.

**Build a bootable USB install stick** — one command downloads the netinst,
builds the (isohybrid) ISO, and flashes it to the stick:

For 0.2.2, set the same local carrier before invoking a command that builds the
ISO:

```sh
export PLEBIAN_OS_OLLAMA_CARRIER=/path/to/ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz
build/make-usb.sh --list                       # find your USB device
build/build_usb_image.py --device /dev/sdX     # safest physical USB flow
build/make-usb.sh --device /dev/sdX            # shell flow; installer asks for identity
build/make-usb.sh --device /dev/sdX --dry-run  # preview, write nothing
build/make-usb.sh                              # just build the ISO (no --device)
build/make-usb.sh --netinst local.iso --device /dev/sdX   # use a local netinst
```

Both builders leave identity and target-disk selection to Debian Installer on
normal physical USB boots. A deliberately separate
`build_usb_image.py --unattended-profile` accepts protected CI/lab identity
inputs; unattended disk and SSH flags require that profile. Both flashers refuse
partitions and every disk beneath critical filesystems
or active swap (including multi-disk RAID/device-mapper stacks), show what they
will erase, and make you retype the device path. A target is admitted normally
when the kernel reports `RM=1`, `TRAN=usb`, or `HOTPLUG=1`, covering USB sticks
whose controllers expose fixed media. `--yes` skips the typed gate only with one
of those signals; `--force` overrides only that evidence check and still requires
the exact device path. The shell builder makes a fresh ISO by default; `--iso`
or `--reuse-iso` is required to trust an existing artifact.

## Layout

| Path | What |
|---|---|
| `provision/plebian-os-provision.sh` | the provisioner: apt deps → clone pleb → `pleb install` → set the session |
| `provision/plebian-os-firstboot.service` | systemd oneshot that runs it once on first boot |
| `provision/lightdm-gtk-greeter.conf` | fixed greeter override selecting the installed Plebian wallpaper |
| `provision/plebian-os-nvidia-driver` | optional NVIDIA driver installer; put on `PATH`, never run automatically ([below](#optional-nvidia-driver)) |
| `preseed/preseed.cfg` | a regular Debian install, no desktop task, wires in the provisioner |
| `build/remaster-iso.sh` | inject the preseed + provisioner into a trixie netinst ISO |
| `build/brand-installer.py` | validate artwork, brand BIOS/UEFI text, and refresh Debian's existing media-check entries |
| `assets/installer/` | editable logo, installer-ready artwork, provenance, and licensing |
| `assets/desktop/` | matching desktop wallpaper, installed at `/usr/share/plebian-os/wallpapers/plebian-os.png` |
| `build/make-usb.sh` | build the ISO and flash it to a USB stick (with safety guards) |
| `build/acceptance-vm.sh` | automated VirtualBox release gate: clean candidate binding, instrumented install, lifecycle checks, checksummed report |
| `build/acceptance-release-iso.sh` | validate the exact strict ISO closure and prepare operator-driven BIOS and EFI installs |
| `build/install-vm-from-usb-iso.sh` | build a USB-style ISO, then install it in a 4 GB / 4-core VirtualBox VM |
| `bootstrap.sh` | run the provisioner on an already-installed Debian |
| `VERSION` / `releases/*.env` | shared release version + coordinated pin manifests |
| `RELEASING.md` | how to cut a coordinated pleb/kilix/kilix-95/plebian-os release |
| `UPGRADING.md` / `releases/upgrade-policy.json` | supported upgrade paths, preservation and rollback gate |

Every remastered ISO also stages `/etc/plebian-os/build-info.env` and
`/etc/default/plebian-os` into the installed system. The manifest records the
Plebian-OS commit/dirty state, source Debian ISO checksum, installer and desktop
artwork checksums, voice source/library/model URLs and checksums, and the
repo/ref/provider knobs used for that image; the firstboot env is what
`plebian-os-firstboot.service` reads when it provisions the installed system.
After provisioning finishes, `/var/lib/plebian-os/packages.list`,
`versions.env`, and `apt-sources.list` record the final installed packages,
resolved source commits, tool/engine versions, and apt indexes actually used.
For 0.2.2, `apt-sources.list` records the live Debian indexes used during
installation and subsequent updates or re-provisioning. Historical images
with a timestamped install policy record snapshot indexes until the machine
migrates to live sources, then record the live indexes they resolved against.

## Optional NVIDIA driver

Plebian-OS ships the open-source **nouveau** driver, which drives a display on
any supported NVIDIA card, needs no out-of-tree kernel module, and never breaks
on a kernel upgrade. For most machines that is the right answer and there is
nothing to do.

What nouveau cannot provide is CUDA (it exposes no compute API at all),
NVENC/NVDEC hardware video encode and decode, and full memory/core clocks on
recent silicon — its reclocking is limited or absent there, so the card runs
well below its rated speed.

Machines that need any of those can install NVIDIA's proprietary driver with:

```sh
plebian-os-nvidia-driver --check      # read-only preflight; no root needed
sudo plebian-os-nvidia-driver --install
sudo reboot
plebian-os-nvidia-driver --status     # verify; also try nvidia-smi
```

`sudo plebian-os-nvidia-driver --rollback` purges the driver and returns the
machine to nouveau.

This is **entirely optional**. The provisioner puts the helper on `PATH` so it
is discoverable, and never runs it — nothing in the image depends on it, and no
NVIDIA package is installed by default.

It installs the Debian way: the driver comes from Debian's `non-free`
component as a `.deb`, `nvidia-detect` chooses the package by PCI ID, the
kernel module is built by DKMS so it rebuilds itself on future kernel upgrades,
and nouveau is blacklisted by the driver package's own maintainer scripts. It
never fetches the `.run` installer from nvidia.com, which installs outside dpkg
and silently breaks on the next kernel update.

**It refuses when the hardware is too old.** NVIDIA drops older GPU families
from each driver branch, and Debian retires the matching legacy packages as
they go unmaintained upstream. If `nvidia-detect` steers the card to a legacy
series that is no longer in the archive — or reports it as unsupported
outright — the helper stops before installing anything and says so. Installing
the current driver on such a card produces a machine whose X server will not
start after the reboot; staying on nouveau is the correct outcome, and the
helper leaves it there.

On hybrid-graphics laptops the integrated GPU keeps driving the display, which
is expected. Run individual programs on the NVIDIA GPU with PRIME render
offload:

```sh
__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia <program>
```

CUDA needs none of that — it addresses the device directly.

## Plebian-OS vs. Plebian

The sibling **plebian** project is the *console-only* take: no X, no display
manager — kilix runs on the bare virtual terminals via a per-VT cage compositor,
`Ctrl+Alt+F1…F11` switching between independent kilix VTs. **Plebian-OS** is the
*graphical desktop* take: a normal LightDM login whose session is a
screen-filling Kilix with its own controls visible (via Pleb + Xorg). Same
spirit — "a machine whose desktop is Kilix" — reached the way a desktop distro does it (display manager + X session)
rather than by replacing the console. Pick plebian for a headless/console box,
Plebian-OS for a desktop-shaped one.

## Requirements

- An AMD64 machine for the selected 0.2.3 binary closure. ARM64
  development builds require their own matching artifacts and qualification.
- A GPU with a KMS/DRM driver for hardware GL, or llvmpipe software GL as a
  fallback (kilix is a GPU terminal). No graphics at all → the greeter still
  works; the Pleb session falls back to a screen-filled kilix or a plain xterm.
- A wired network on first boot. The release image installs pleb and kilix
  from the disc; first boot still uses the network for payloads that are not
  packages. A machine with only
  wireless networking cannot join a network before provisioning.
- Go for the Kilix fork build. 0.2.3 builds the engine with Debian's
  `golang-1.27-go` and `golang-1.27-src` 1.27.4-1~bpo13+1, pinned by file
  name, size and SHA-256. Installs and upgrades take those files from
  trixie-backports, then snapshot.debian.org, then the
  `debian-go-1.27.4-1-bpo13-1` release mirror, and install nothing unless
  every file matches. Older release closures keep the go.dev archive path
  (`PLEBIAN_OS_KILIX_GO_VERSION` plus the architecture-specific
  `PLEBIAN_OS_KILIX_GO_SHA256_AMD64` / `_ARM64` pins, installed through Pleb's
  checksum-verifying, rollback-safe helper with its `.pleb-source` stamp). Release-controlled pins persist into `/etc/pleb/closure.env`;
  operator choices remain in `/etc/pleb/session.env`.
- 4 GiB RAM is the release-tested installation baseline because the fork build
  compiles large generated Go packages during firstboot. Lower-memory runtime
  use remains possible after installation, but builders warn below 4 GiB.

Release-controlled source and artifact pins live in `/etc/pleb/closure.env`.
The selector migrates older mixed files and updates those pins transactionally;
do not edit them by hand. `/etc/pleb/session.env` retains operator choices,
comments and unknown keys. Session desktop/kiosk policy is also recorded in
`/etc/default/plebian-os`; selecting a release preserves installed choices.
See [UPGRADING.md](UPGRADING.md) for precedence and migration details. Fresh images
default to `PLEBIAN_OS_DESKTOP=1` and `PLEBIAN_OS_KIOSK=0`: LightDM logs into
the main screen-filling Kilix instance with its chrome visible and the external
Kilix-95 provider already running as page 1. Exiting Kilix returns to the greeter
instead of respawning it. `KILIX_DESKTOP_FLAVOR=95` makes the release appearance
explicitly 95 rather than XP. Setting `PLEBIAN_OS_DESKTOP=0` is the opt-in shell
mode; it starts a bare shell in page 1, from which `kilix desktop` can still open
the selected provider in another Kilix page. In desktop mode,
`KILIX_DESKTOP_PROVIDER` can be
`auto`, `builtin`, `external`, `xp`, `cap`, `tui`, `land`, `command`, or
`none`; `cap` downloads and locally builds Kilix Cap, `tui` installs the Kilix
TUI desktop from the pinned `kilix-tui-utils` checkout, and `land` downloads
and builds Kilix Land with its recursive dependencies. `command` uses
`KILIX_DESKTOP_COMMAND` for other desktops. `KILIX_DESKTOP_FLAVOR=95|xp`
selects the first-launch Kilix 95 flavor, and `none` behaves like a plain shell
session. Kilix Cap uses `KILIX_CAP_*`, Kilix TUI uses
`KILIX_TUI_UTILS_*`, Kilix Land uses `KILIX_LAND_DESKTOP_*`, and external
Kilix 95 uses `KILIX95_*`. The Cap, TUI, and Land source commits are inherited
through the pinned Kilix commit rather than receiving independent
coordinated-release keys. Set
`PLEBIAN_OS_BUILD_KILIX_FORK=0` only when
you deliberately want to allow the prebuilt fallback engine. Release-style
images can set `PLEBIAN_OS_RELEASE_MODE=1`, `PLEBIAN_OS_NETINST_URL`,
`PLEBIAN_OS_NETINST_SHA256`, `PLEBIAN_OS_APT_SNAPSHOT`, `PLEB_REF`, `KILIX_REF`,
`KILIX95_REF`, `KILIX_PREBUILT_VERSION`, `KILIX_PREBUILT_SHA256`, and the exact
Go version/architecture checksums before building. Simpler: set
`PLEBIAN_OS_RELEASE=0.2.3` to load the release pin manifest from
[`releases/0.2.3.env`](releases/0.2.3.env) (see
[RELEASING.md](RELEASING.md)). This selects build inputs for an image; it is
not an upgrade of an installed machine. The current manifest leaves `PLEBIAN_OS_APT_SNAPSHOT` empty:
apt tracks the signed live Debian `trixie`, `trixie-updates`, and
`trixie-security` suites with replay protection enabled, and
`unattended-upgrades` applies Debian security updates daily without rebooting.
On historical snapshot-based installs, the installer's `sources.list` is
retired to `/etc/apt/sources.list.plebian-os-installer-snapshot` (a file you want kept
as your own can carry the line `# plebian-os: keep`; see
[UPGRADING.md](UPGRADING.md#debian-security-updates)); sources Plebian-OS
disabled for the install are restored, and operator sources that already
provide live Debian are used as they are.
Enabled release-mode `uv` installs require exact version/checksum pins and are
verified after installation. The 0.1.9 policy requires `uv` 0.12.3 and rejects
a final manifest that disables it or changes its verified installer checksum.
Installed package/source/tool manifests make the resolved result auditable.

## License

Except where a file says otherwise, Plebian-OS code and project documentation
are released under the [MIT License](LICENSE). The installer and desktop
artwork listed in
[`assets/installer/ATTRIBUTION.md`](assets/installer/ATTRIBUTION.md) are
separate works distributed under `GPL-2.0-or-later`; the complete license text
is in [`assets/COPYING.GPL-2`](assets/COPYING.GPL-2). Components supplied by
Debian or fetched from Pleb, Kilix, and other upstream projects retain their own
licenses.
