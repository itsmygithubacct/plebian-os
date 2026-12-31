# Plebian-OS upgrade policy

This policy starts with **Plebian-OS 0.1.7**. It is also encoded for tooling in
[`releases/upgrade-policy.json`](releases/upgrade-policy.json).

## Installing 0.2.4

**Install 0.2.4 fresh.** This is the first Debian package release. Back up
your system before installing. There is no supported in-place upgrade from
0.2.3. Its [converter](releases/0.2.4-notes.md#install-and-update) is best
effort and unqualified. A conversion run cannot establish upgrade support.
An older updater can still discover 0.2.4 as the latest release. The
0.2.4 selector stops before changing the checkout configuration and
directs you to install from the image.

On 0.2.4, `pleb update` and `kilix update` use APT. They do not select
a source tag. There is no package rollback command. After an interrupted
transaction, wait for the package manager to exit, then run
`sudo dpkg --configure -a` and `sudo dpkg --audit`. Recover individual
packages by reinstalling them and restore lost data from your backup.

The source selector, checkout rollback and adjacent-release procedure
below apply to supported source upgrades through 0.2.3. The last such
upgrade starts at 0.2.2. For a 0.2.3 release candidate, see **The 0.2.2 to
0.2.3 transition**. Never point an installed updater at a development
branch. A supported upgrade requires publication of the target manifest,
notes, artifacts and acceptance evidence for that exact path.

## Architecture qualification

The selected 0.2.2 and 0.2.3 closures are AMD64-only. ARM64 package handling in the Qt and
player helpers does not qualify an ARM64 release: the required EnCodec
converter, native runtime, patched Qt bundle and player must all have reviewed
ARM64 artifacts selected together. The selector refuses this closure on ARM64
before changing installed release configuration, including during a dry run.
Provisioning and updates also refuse it before their stack transactions.
Disabling dictation or Waydroid does not bypass required runtime qualification.
The native package inspector accepts an explicit `amd64` or `arm64` selection;
the installed helper obtains that selection from dpkg. ARM64 offers must carry
`tools/debian-dependencies-arm64.json` in their exact source archive. Package
architecture, loader identity, library owners and rollback archives must match
the native selection. This support does not supply missing ARM64 dependency
packages or converter artifacts.
The current Waydroid first-use closure remains AMD64-only. The bundled Kilix
Ollama runtime, optional diarization converter and Vulkan TTS installer also
currently require AMD64; their ARM64 availability must be qualified separately.

An ARM64 machine starting at 0.2.0 has no qualified direct 0.2.2 upgrade path.
A future ARM64 release must explicitly qualify that exact hop, including
interrupted-update recovery and package/configuration rollback, or qualify
every intermediate release on ARM64. Source and package fixtures alone do not
establish either path.

## Baseline and supported paths

- Install 0.1.7 fresh when the machine runs anything older. In particular,
  0.1.2 to 0.1.7 is not a supported in-place upgrade.
- 0.1.3, 0.1.4, and 0.1.5 were not coordinated stack releases. 0.1.6 was an
  unpublished candidate. None is an upgrade source or destination.
- 0.1.7 is the first supported upgrade **source**. By default the source
  is the immediately previous published release, even when unused version
  numbers lie between releases.
- 0.2.4 is a fresh-install baseline. Its target exception in
  `releases/upgrade-policy.json` covers only the transition to packages.
  It does not qualify a skip over 0.2.4 or exempt any later target.
- A direct upgrade which skips a published release is supported only when that
  exact start-to-target path is named in the target release notes and passes
  the same acceptance gate. Otherwise upgrade one published release at a time.

A fresh installation cannot count as evidence of a supported upgrade.

## What an upgrade must preserve

A successful supported upgrade changes the coordinated release-controlled
version, refs, and immutable dependency pins together. It must preserve:

- user files and home-directory data;
- application state under `~/.local/gpu_terminal`, including desktop state,
  game saves, transcripts, and provider data;
- operator choices in `/etc/pleb/session.env` which are not release-controlled
  pins, including session, provider, storage, and kiosk choices;
- the shared `settings.conf`, including appearance, logging, thermal, audio,
  network, and game settings; and
- custom wallpaper and desktop layout selections.

A release may deliberately migrate a setting only when its release notes name
the old and new representation, the migration is tested, and rollback restores
the previous representation. Unknown keys and newer-schema data must not be
silently discarded.

Release-controlled keys include the coordinated version/release mode, every
`*_REF` source pin in the release manifest (ten component pins as of 0.2.2,
since the system-monitor, desktop-SDK, IceWM, media-SDK and Waydroid
components joined the closure in 0.2.1; 0.2.3 adds the Kilix Secrets and
Neuronte pins), the Debian source policy and installer input, the Kilix
engine and Go pins, and enabled optional-closure pins such as Kilix Voice. Those keys move as
one reviewed target closure; mixing old and new release pins is unsupported.
RC6 declares `PLEBIAN_OS_APT_SNAPSHOT=` to use signed live Debian sources from
installation onward. A historical nonempty timestamp remains an install-time
resolution pin; it does not freeze an installed 0.2.2 machine's Debian packages.

RC6 additionally delivers the patched Qt5 and Qt6 GUI packages as one
checksum-bound runtime bundle. Only `libqt5gui5t64` and `libqt6gui6` are pinned
to their qualified package versions; other Debian security updates continue
normally. `/usr/sbin/plebian-os-qt-runtime --verify` checks those versions
and the installed QtGui, QtXcbQpa, and XCB plugin bytes. The OS updater saves
the actual prior GUI package archives before replacement and restores them if
the enclosing update fails.

A later qualified Qt bundle must use a higher `+plebianrc6.N` package version
and move all three `PLEBIAN_OS_QT_RUNTIME_*` release fields together. The same
version cannot carry changed package bytes. Do not remove the two preferences
before a replacement has passed runtime qualification. A Qt upstream/ABI
version change also updates the runtime helper's supported versions and file
digests; keep the complete corresponding Debian source packages with the
binary artifacts.

Beginning with 0.2.2, release-controlled pins live in `closure.env` rather than
beside operator choices. Image installs use root-owned mode-0644
`/etc/pleb/closure.env`; standalone Pleb installs use user-owned mode-0600
`$PLEB_CONFIG_HOME/closure.env`. The adjacent `session.env` retains operator
comments, unknown keys, paths, providers, kiosk policy, and appearance choices.
Both readers load the pair in the same order, and the selector migrates an old
mixed file transactionally and idempotently. Do not edit `closure.env` by hand.
`PLEBIAN_OS_DESKTOP` and `PLEBIAN_OS_KIOSK` are fresh-image defaults, not
release-controlled hop inputs: after installation their values are operator
policy in `/etc/default/plebian-os`, and selecting a closure validates the
target defaults without changing the installed choices.

### The 0.2.0 shared-credential transition

The 0.2.0 image created the fixed `pleb` account with a documented starter
password. A 0.2.0-to-0.2.1 update must preserve the account name, password hash,
hostname, home ownership, autologin choice, and every user file; it never asks
the installer identity questions again and never rewrites the password.

During the OS-layer transaction, 0.2.1 compares the installed hash with the
historical starter password through `crypt(3)`. If it still matches and an
OpenSSH server is installed, the updater writes one root-owned OpenSSH drop-in
that disables password and keyboard-interactive authentication for that user
only. Public-key access and every other account retain their prior policy, and
the local desktop password-change warning remains available. Changing the
password through that warning removes the exact managed drop-in and reloads
OpenSSH; a different file at that path is never replaced or removed.

If the account was already hardened, remote policy is left untouched. Fresh
0.2.1 installs carry a root-owned identity-profile record and do not install
the legacy helper or its narrow sudo grant. The updater treats a malformed
identity record, ambiguous root-run legacy account, unsafe SSH path, invalid
effective SSH policy, or reload failure as an update failure. Its outer
transaction restores both the prior drop-in state and the running SSH policy.

### The 0.2.1 to 0.2.2 transition

Fresh 0.2.2 installation media carries the pinned Ollama runtime archive and
installs the local service during provisioning. The archive is not a Git object,
so the 0.2.2 `plebian-os-update` path could not acquire it: a 0.2.1 machine
updated to 0.2.2 did not receive the Ollama runtime. 0.2.3 closes that gap: its
updater downloads the separately published carrier
(`PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL`), checks it against the release
manifest size and SHA-256 before extraction, and installs it inside the update
transaction (see **The 0.2.2 to 0.2.3 transition**).

Nothing migrates. These things change under an upgrader, all preserved or
release-controlled by the rules above:

- The package sources move from the release's Debian snapshot to live Debian
  with daily security updates, after the first successful update to 0.2.2
  commits; fresh RC6 media uses live Debian throughout installation and first
  boot. See **Debian security updates** below.
- `feh` is newly installed as the still-image viewer. An upgrader who already
  has another image viewer keeps it; this only adds the package.
- `/etc/xdg-desktop-portal/pleb-portals.conf` is a new **release-managed** file,
  written inside the OS-layer transaction beside the LightDM session pin and
  removed by a rollback. It is not an operator file.
- The session now starts two `autocutsel` holders so copied text outlives the
  app that copied it. Opting out is an **operator choice**: `PLEB_CLIPBOARD=off`
  (or `=clipboard`) in `/etc/pleb/session.env` or the user's
  `~/.local/gpu_terminal/pleb/config/session.env`, both of which an upgrade
  preserves.
- `KILIX_RUN_BROWSER_PROFILE` in Kilix's `kilix.env` names a persistent browser
  profile for contained browsers. Operator choice, preserved; the profile
  directory it names lives under `~/.local/gpu_terminal` and is application
  state.
- Throwaway browser profiles under `~/.local/gpu_terminal/kilix/session/app-profiles`
  are now reaped as soon as their owning process is gone. An upgrader who had
  accumulated them will see that directory shrink on the first browser launch;
  nothing a live process owns is touched.
- **The dictation model is now acquired on first use, not by the image.** An
  upgrade to 0.2.2 stops provisioning the Vosk `small-en-us` acoustic model and
  stops downloading it unattended; the update hands `pleb` the read-aloud-only
  leg. A model you already have is **application state and is preserved**: it
  lives under `~/.local/gpu_terminal`, the update does not remove it, and
  dictation keeps working across the upgrade. A machine that did not have one
  will not acquire one silently. The integrated rc1 closure carries the
  first-use acceptance flow, so a user without a model can install it through
  `kilix models install vosk-model-small-en-us-0.15` after accepting its
  licence. A previous 0.2.1 acceptance is not imported; accept again through
  the licence screen. Amp's unavailable-model refusal is silent. A supplied
  `--from DIR` install records acceptance, not the source or provenance of the
  files. The 0.2.2 release did not exercise that flow in a built guest; the
  0.2.3 release notes record its installed-image checks. Re-provisioning a machine that already carries a
  model leaves it in place, without claiming who accepted it or when. Re-provisioning a machine that already carries a model is
  supported and leaves the model alone, whether its user accepted that model
  at first use or 0.2.1's firstboot fetched it before the upgrade — 0.2.2
  cannot tell those apart and does not claim to: what it checks is that this
  run installed nothing, not who consented to what an earlier release
  installed. Rollback to 0.2.1
  restores the previous behaviour, and a model the machine already carries —
  whichever release put it there — satisfies 0.2.1's firstboot check, so a
  downgrade does not re-download it. (It cannot be a model 0.2.2 installed:
  0.2.2 installs none, and the route to acquire one is the gap this section
  opens with.)
  `PLEBIAN_OS_INSTALL_VOICE_MODEL` stays a release-controlled key and keeps its
  value; it now declares that the release advertises that first-use pull. This
  is the migration owner decision OD-BB requires the notes to name, and
  `releases/0.2.2-notes.md` names the old and new representation in full.

### The 0.2.2 to 0.2.3 transition

`pleb update --to 0.2.3` is the supported hop from 0.2.2, on installed images
and standalone machines. Nothing an operator chose migrates; these things
change under an upgrader, all preserved or release-controlled by the rules
above:

- **New release-controlled keys.** These keys move with the closure:
  - `KILIX_SECRETS_*` and `NEURONTE_*`;
  - the Debian Go file pins (`PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION` and the
    `PLEBIAN_OS_KILIX_GO_DEB_*` names, sizes, SHA-256 values, snapshot and
    mirror);
  - `PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL`.

  Selections made by 0.2.3 also record `PLEBIAN_OS_RELEASE_TAG` and
  `PLEBIAN_OS_RELEASE_TAG_OBJECT` in `closure.env`. `pleb update --show` lists
  them. Rollback to 0.2.2 restores the previous `closure.env`.
- **Kilix Go.** The engine builds with Debian's Go 1.27.4 from
  trixie-backports instead of the go.dev archive, with the snapshot and
  release-mirror fallback described under **Debian security updates**. The
  go.dev archive stays for older closures.
- **Runtimes installed on upgrade.** The update installs these runtimes, each
  checked against its pin. A failed update restores the previous installation
  or its absence.
  - the pinned Ollama runtime, which stays installed after a rollback, like the
    Ollama converter;
  - Kilix Secrets, Zell 0.1.1 and `/usr/local/bin/zell`, the Claudex app, and
    kilix-llm's launcher and pinned source, with nothing compiled;
  - the slim Neuronte v2 set under `~/.local/gpu_terminal/sources/neuronte`,
    fetched into its own `neuronte-v2` component cache;
  - the Waydroid first-use helper. Waydroid itself is not installed.
- **Model files on upgrade.** This applies to installations that upgrade from
  source checkouts. Installations made from Debian packages (0.2.4 media) are
  upgraded by apt, which downloads and changes no model. A machine that lacks
  the image's offline models downloads them as root, checked against the image
  pins:
  - Paradee and `en_core_web_sm`;
  - the espeak-ng source;
  - PDF Conversion's page OCR models;
  - the Playalong defaults, unless the Playalong page or one of their licences
    was declined.

  A failed download changes nothing, and the next update tries again. LFM2
  is neither staged nor
  downloaded; Kilix Ask uses its grammar until the user installs LFM2, and a
  machine that has delivery v9 keeps it (see **The 0.2.3 Kilix Ask command
  model** below).
- **Debian packages added.** The update installs `redshift`, Tesseract,
  `python3-torch` and the converter dependencies, plus Zell's dependencies:
  upower, bluez, scrot, brightnessctl, power-profiles-daemon, nftables and
  wtmpdb. Release packages come only from Debian and Plebian files: release
  installs and updates use a private apt configuration that holds only Debian
  archive sources.
  - An operator apt source, such as NVIDIA CUDA, stays configured, but its
    source files, pins, `/etc/apt/apt.conf` and `apt.conf.d` snippets do not
    apply to release packages, and packages installed from it are never
    removed.
  - A proxy set in `apt.conf` or `apt.conf.d` (`Acquire::http`, `https` or
    `ftp` `::Proxy`, including a per-host `DIRECT`) is carried after its value
    is checked, including an authenticated proxy
    (`http://user:pass@host:port/`, as the Debian installer writes it). Proxy
    values are never printed. A `Proxy-Auto-Detect` program is never run for
    release packages.
  - In release mode, an install or update that cannot reach the Debian archive
    stops with "could not reach the Debian archive; check the network
    connection and the apt proxy" instead of continuing on stale package
    lists.
  - Plebian-OS's own Qt runtime pin is kept by its exact file name. In release
    mode the Qt runtime is verified after the dependency step, and a failed
    check stops the step.
  - In release mode, `pleb install` and the Kilix build-dependency step refuse
    a missing package by name ("release package closure is incomplete;
    missing …") instead of installing it from the system apt. A held package,
    or one installed for a second architecture, counts as installed. The
    message says what to do ("run 'plebian-os-update --revalidate-current' to reinstall this release's
    packages; if it is still missing, report it").
  - On rollback, packages that appeared during a package step are removed
    when nothing else would be removed with them (see **Interrupted updates
    and package rollback**).
- **SSH.** The update installs the `plebian-os-ssh-server` helper but does not
  install or enable openssh-server and does not ask. To turn SSH on, run
  `sudo plebian-os-ssh-server enable`, or use Kilix 95's Start ▸ System ▸
  Remote login (SSH), which asks `Turn SSH on now? [y/N]` before sudo asks for
  a password.
  - Enable refuses, before installing anything, while any account still has
    the 0.2.0 starter password, and names each such account. Change your own
    with `passwd` and another with `sudo passwd NAME` (or lock it with
    `sudo passwd -l NAME`), then run enable again.
  - Enable and disable end by printing the real state, and
    `sudo plebian-os-ssh-server status` reports the same.
  - A failed enable turns SSH off again, unless it was on before the run.
  - A half-installed openssh-server is held off (its units are masked), so a
    later `dpkg --configure -a` does not start it; the next successful enable
    removes those masks.
  - Disable also masks the extra sockets systemd binds for SSH, including
    AF_VSOCK in a virtual machine.

  If SSH was turned on and the
  update is later rolled back to a release without the helper, SSH stays on.
  Turn it off with `sudo systemctl disable --now ssh.service ssh.socket`, plus
  `sudo systemctl mask --now sshd-vsock.socket sshd-unix-local.socket` for the
  extra sockets systemd binds once sshd is installed, or remove it entirely
  with `sudo apt-get purge openssh-server`.
- **Kilix 95 caches.** Bytecode and startup letter caches are prepared as the
  desktop user after the stack commits, bounded at 600 seconds. Failure only
  warns.

**From a 0.2.3 release candidate (RC1–RC9).** Such a machine already records
version 0.2.3, so a bare `pleb update`, `pleb update --latest` and
`plebian-os-update` treat it as current. Move it once with
`pleb update --to 0.2.3`. Do not use `--latest` on a candidate:
- before 0.2.3 is published, it names 0.2.2 and asks to downgrade;
- after publication, it stays on the candidate.

The source selector records the selected 0.2.3 tag. Moving a
packaged 0.2.4 candidate to a final release depends on the versions
available through APT. A package rebuilt at the same version will not
automatically replace the installed copy.

**Standalone machines that never selected a release.** `pleb update --to 0.2.3`
makes the first selection and records where each checkout stands. A failed
apply, or `pleb update --rollback`, returns the machine to no selected closure.
Releases before 0.2.3 cannot be a first selection. A Pleb whose VERSION is
0.2.1 first runs a bare `pleb update`, then `pleb update --to 0.2.3`.

**Interrupted updates and package rollback.** Packages that appear during a
package step can be removed on rollback:
- `pleb install` and `pleb update` include builds, so that window is the whole
  step;
- the native runtime window covers only `install-dependencies` and `apply`,
  and only when the script defines the window helpers. The provisioner does
  not.

Packages installed while no package step is running, packages already
installed, and Debian upgrades are kept. If removing an added package would
remove something else, the updater says so and keeps it. If the transaction
also removed a package that was already installed, the new packages are kept
and the updater says so. A window left by another process, including
`--recover-interrupted` after a kill, removes nothing.

An interrupted update (status 130, 143 or 129) prints `interrupted; rolling
back` and records that line in the updater log, `update.log` under the Pleb
state directory:
- the package-step helper inherits the log and writes the line when a group
  signal reaches it;
- the updater's interrupt trap writes it again, and rollback writes it again;
- a signal sent only to the updater's own process prints nothing until the
  shielded step returns.

The log refuses a symlink, is mode 0600, and rotates past one megabyte. The
restore outcome is printed and logged as well.

A release hop that is interrupted while its update is still running restores
the previous closure only after that update has finished rolling back. The
update restores its own snapshot of `/etc/pleb/session.env`,
`plebian-os-select-closure` and `plebian-os-update`, taken after the
selection; a closure rollback that ran first would be overwritten, with its
recovery record already marked restored. So `plebian-os-select-closure
--rollback` waits, up to 30 minutes (`PLEBIAN_OS_SELECT_UPDATE_WAIT_SECONDS`),
for a running update's stack transaction to end. If that update is still
running then, the rollback exits 13 and changes nothing, and its recovery
record stays restorable: run `pleb update --rollback` again once the update
has finished. The wait is in the selector, so it applies whichever Pleb drives
the hop, including a published Pleb that does not defer a hangup (SIGHUP) the
way it defers Ctrl-C and SIGTERM.

A terminal that goes away mid-update (a closed or dropped ssh session) can
interrupt the update: `sudo` signals the package step it started on that
terminal, so the step can end early and the update rolls back. The rollback
can finish, or stop part-way with its recovery data retained in a
`stack-rollback.*` directory under the Pleb state directory and a root snapshot
under `/var/lib/plebian-os`. When the terminal has hung up, the selector and the
updater lose only their terminal messages: the updater's lines are in
`update.log`, and its rollback and the selector's restore still run. The
selector's rollback has by then restored `/etc/pleb/session.env` and removed
`closure.env`. Pleb's hop marker (`release-hop/active` and `phase`, `selected`
or `selecting`, in the Pleb state directory) may still be there.

The selector records what it did. Whatever the terminal shows, a `--rollback`
also appends its messages (restored, already rolled back, settled the marker,
nothing was replaced, refused) to `update.log` in the Pleb state directory, one
line each prefixed `plebian-os-select-closure:`. It never follows a symlink and
a failure to write is ignored. On a standalone machine, which has no OS updater,
that file can therefore hold only these lines.

**The selector settles the marker.** It removes `active`, `phase` and
`baseline` itself, and logs "settled the interrupted release hop's marker", in
two places:
- after a rollback bound to the hop's own record that fully succeeded, or that
  answered "already rolled back": a marker in phase `selecting` or `selected`,
  logged as "the closure was already restored";
- where an interrupted selection replaced nothing (its pending marker still
  equals the installed files, or a same-tag reselect left the closure
  installed): a marker in phase `selecting` only, logged as "nothing was
  replaced".

Every other guard applies to both: an image (a standalone machine keeps its
marker, because Pleb's recovery also puts its checkouts back); a request bound to
the hop's tag object; `active` well formed (4 lines as written by Pleb 0.2.2, or
5) with that tag object as its third line; every file a regular file owned by the
invoking user under a real release-hop directory; and no retained
failed-rollback directory. A `complete` marker, a marker for another tag, a
failed rollback and the wait for a running update (status 13) leave it alone.
By the 0.2.2 Pleb's code, once the marker is gone a plain `pleb update` stays on
0.2.2 and reports that 0.2.3 is available (it does not move), `pleb update
--rollback` exits 1 with "no selected release closure is available to roll
back" and changes nothing, and `pleb update --to 0.2.3` is an ordinary hop.

**An early drop.** A hangup before the selector has replaced the closure can
leave the marker in phase `selecting`. On an image, the 0.2.2 Pleb's first plain
`pleb update` then has the selector settle the marker ("the interrupted selection
had not replaced the closure ..." and "settled the interrupted release hop's
marker") and reports "interrupted release hop is blocked: previous-stack
reconciliation failed" once, because its reconcile needs the update lock the
command holds. The marker is gone by then, so the next plain `pleb update` runs
normally on 0.2.2. `pleb update --to 0.2.3` and `pleb update --rollback` hand the
lock over and recover.

**If a marker is left** (the selector never got that far because its caller was
killed first, a retained failed-rollback directory exists, or the marker did not
match), the next Pleb run recovers it, and the installed Pleb decides how:
- **The 0.2.2 Pleb (2dd44b0)** after a dropped `pleb update --to 0.2.3` (a
  4-line marker, which it reads).
  - *On an image,* a plain `pleb update` cannot finish the recovery while a marker
    is left: it holds the update lock the updater it runs needs, so it reports the
    hop as blocked (with no marker it is unaffected). `pleb update --rollback` and
    `pleb update --to 0.2.3` hand the lock over; the selector answers "already
    rolled back" and the bare 0.2.2 updater then runs. By the code that updater
    moves to the latest release, so both end on 0.2.3.
  - *On a standalone machine* the reconcile is a nested, pinned `pleb update`. On
    a guest dropped mid-hop the Pleb checkout had already advanced to the 0.2.3
    pin, so the 0.2.3 Pleb ran the recovery and handed the lock over: a plain
    `pleb update` and `pleb update --rollback` both reconciled to the 0.2.2 pins,
    cleared the marker and ended on 0.2.2, and `pleb update --to 0.2.3`
    completed the hop. The 0.2.2 Pleb's own code opens the same lock file without
    being handed the lock, so it would collide as on an image.
- **A hop run through the `pleb-release-hop` driver** (the legacy migration route
  in the Pleb README, which candidates need) leaves a 5-line marker. The
  installed 0.2.2 Pleb refuses it as "malformed", so recovery goes through the
  driver again, with `--to` or `--rollback`.
- **A Pleb from RC9 on, including the 0.2.3 Pleb.** On an image its recovery
  runs `plebian-os-update --revalidate-current`, which stays on the selected
  release, and then clears the hop marker; `pleb update --to 0.2.3` carries on
  with the hop afterwards. A standalone machine reconciles with a `pleb update`
  pinned to the closure (or to the checkout positions recorded before its first
  selection). From the 0.2.3 Pleb on, a plain `pleb update` also hands its update
  lock to that updater, so a plain `pleb update` recovers the hop too. When the
  selector's rollback fails with the marker still `selected`, Pleb treats the
  closure as already restored only if the `session.env` and `closure.env`
  hashes equal the ones it recorded before the hop and, on an image, the
  installed selector is no longer the target's. It prints the selector's status
  and carries on; otherwise the hop stays blocked.

On an image, the 0.2.2 updater's `--revalidate-current` redeploys the OS layer
from the pinned Plebian-OS checkout (its refresh step, then the dependencies,
the native runtime and the Pleb and Kilix checkouts at their pins). It does not
restore a part-way rollback from the retained data: the retained directories do
not block updates, `--recover-interrupted` leaves them alone, and the next
update names them with the commands to remove them. Files that only 0.2.3
installs (its Qt, mpv and SSH helpers under `/usr/local/sbin`, for example) stay
where the interrupted update put them until a later 0.2.3 update replaces them.

If the hop's record is already restored but the installed session or closure has
changed since, a rollback bound to that hop refuses with "this hop's recovery
record is already restored and the installed session or closure has changed
since" and restores nothing; it never falls back to an older record. That can
follow something else selecting a release or editing `session.env`, or a
reconcile that committed (its session-defaults write to `/etc/pleb/session.env`,
the window-manager and lock defaults, is part of what it commits; a failure
before the commit restores the file) and then failed in a step after the
commit. If the installed closure is the one you want,
remove Pleb's hop marker: `release-hop/active`, `phase` and `baseline` under the
Pleb state directory (normally `~/.local/gpu_terminal/pleb/state`), and
`unselected-checkouts` there if it exists. That last file exists only after a
standalone first selection, where Pleb uses it to put the checkouts back when it
rolls that selection back; once you keep the closure it is not used, so removing
it is harmless. Change releases afterwards with `pleb update --to <version>`.

A manual `plebian-os-select-closure --rollback` has no trusted tag. It restores
the newest record not yet restored, which on a machine with selection history can
be an older hop's. To undo the hop that was interrupted, use `pleb update
--rollback` (or `pleb update --to <version>` to go forward; a 0.2.3 or later
Pleb also recovers the hop with a plain `pleb update`), and look at
`plebian-os-select-closure --show` first if in doubt.

A same-tag reselect interrupted before the selection is pending, such as the
RC9 → 0.2.3 hop, is recovered as an interrupted reselect when the release
installed before the attempt was already the target and is still installed.
The installed closure is left unchanged. A finished selection whose version
has since moved is not treated as that reselect, and neither is an attempt
whose recorded version differs from the target. A Pleb from before this
change may still label the same-tag recovery as rolled back and revalidate
the current installation; it does not restore an older closure when the
selector exits 0.

Two limits remain (see the 0.2.3 notes' known issues): a Ctrl-C during a
foreground step that does not use sudo, such as the Kilix engine rebuild,
reaches that process, and the updater waits for it to end; SIGKILL or power
loss does not run rollback.

**Package locks.** A machine that updates itself (`apt-daily`,
`unattended-upgrades`) can hold the dpkg lock for minutes. Every package step of
an update now waits for it, up to 600 seconds, instead of failing at once: the
native runtime retries the `lock-frontend` and `lock` takes once every 0.2 s and
prints one line naming the holder it can read ("waiting up to 600s for the dpkg
lock held by process N (name)"), and every `apt-get` of the provisioner, the
updater, the dependency installer, and the Qt and mpv helpers
carry `-o DPkg::Lock::Timeout=600`. It never signals the holder, and the
time spent waiting does not count against the helper's own work limit. If the
lock is still held when the 600 seconds end, the step stops with "the dpkg lock
was still held by ... nothing was changed; run the update again when it has
finished", and the update's rollback runs as for any failed step. The native
runtime shipped in 0.2.2 and took these locks without waiting, so a 0.2.2
update could fail the same way; the Qt and mpv helpers are new in 0.2.3.

### Zell on a fresh 0.2.4 installation

A fresh installation does not carry `zell-0.1.1-x86_64.tar.xz` and does not
install `/usr/local/bin/zell`. The Kilix package provides `zell`. That command
offers the install on first use. An upgrade from an older release still
installs the 0.1.1 runtime, `/usr/local/bin/zell`, the helper, the pin and
the archive, and a failed upgrade restores the previous installation or its
absence. The optional `kilix-zell` package owns `/usr/libexec/kilix-zell`.
The image package does not claim that path. A build that stages the archive
still gives that one payload to the image package.

### The 0.2.3 Kilix Ask command model

- **LFM2 is a first-use download from this candidate.** RC1 through RC9 put the
  command-model archive on the installation media and had every upgrade
  download and stage it (about 1.36 GB). An upgrade no longer downloads or
  stages it. Kilix Ask uses its grammar until the model is installed and asks
  whether to download it on the first interactive `kilix ask` and on the model
  wizard's Local Workflows / Kilix Ask page. A non-interactive Ask never asks.
- **A machine that has delivery v9 keeps the model, without a download.** The
  release's Kilix catalog selects delivery `lfm2-kilix-commands-20261115-v10`,
  whose files other than `notices/NOTICE.txt` are byte-identical to v9's. (The
  release pins must name such a Kilix; with a Kilix whose catalog selects
  another delivery, this step does nothing.) When the
  desktop user has v9 installed with a receipt that covers it, the desktop-user
  step installs v10 from those files through the Content installer's
  supplied-directory path, which verifies every file against the v10 manifest,
  and records the notice receipt (no agreement is recorded or typed). The
  step runs unattended and shows nothing: it records that receipt only where
  the v9 receipt covers the same licence record, and prints where the
  installed terms are (the model's `notices/` directory). If anything is
  missing or differs, a partial v10 directory is in the way, the disk is too
  full, or the receipt store or installer refuses, nothing is installed, a
  receipt the step wrote is withdrawn, and the upgrade continues; Ask then
  offers the download on first use. A saved Ask selection is left unchanged.
- **Older deliveries** (v8 and earlier) hold another weight and are not
  migrated; they get the first-use offer.
- **What stays on disk.** The v9 directory and its receipt stay, so a rollback
  selects them as before. An archive an earlier candidate staged under
  `/usr/local/share/kilix/model-archives/` and its licence documents under
  `/usr/local/share/doc/plebian-os/models/lfm2-kilix-commands-20261106-v9/`
  are not removed: archives there are content-addressed and kept across
  upgrades and rollback, and the documents belong to the v9 files still on
  disk. Once the machine no longer needs a rollback to an RC9 image, an
  administrator may delete the archive
  (`ea03c42ce0f36d12bca1844c558c0fcaeb442887e55e1e7b76ccb3ed632c3a85`) to free
  its space; nothing in 0.2.3 reads it.

## Debian security updates

Fresh RC6 0.2.2 media installs from the signed live Debian `trixie`,
`trixie-updates`, and `trixie-security` archives, and first boot keeps those
sources. `PLEBIAN_OS_APT_SNAPSHOT=` in the release manifest explicitly selects
this policy. Package version floors remain enforced, and the exact installed
versions are recorded in `/var/lib/plebian-os/packages.list`. A live install
does not depend on `snapshot.debian.org` being reachable.

Historical images with a nonempty `PLEBIAN_OS_APT_SNAPSHOT` retain their
timestamped install closure and switch to live Debian at the end of first boot
when running the 0.2.2 provisioner. An installed 0.2.1 machine
switches after its first successful `plebian-os-update` to 0.2.2 commits: the
updater runs `plebian-os-provision --reconcile-apt-sources`, which retires the
installer's snapshot `sources.list`, restores sources Plebian-OS had disabled,
removes the global `Acquire::Check-Valid-Until "false"` that the installer and
earlier provisioners wrote, and writes `plebian-os-debian.sources` unless
operator sources already provide live `trixie`, `trixie-updates`, and
`trixie-security`. 0.2.3 (from RC8) also writes
`plebian-os-debian-backports.sources` for `<codename>-backports` on
`deb.debian.org` whenever live Debian sources are in use, including when
those operator sources already provide the three suites above. A snapshot
pin removes that file along with `plebian-os-debian.sources`. Debian marks
backports `NotAutomatic`, so apt's priority for the suite stays 100 and a
package is installed from it only when an install asks for that suite. 0.2.3
builds the Kilix engine with Debian's `golang-1.27-go` and `golang-1.27-src`
from that suite, pinned by file; when backports has replaced the upload, the
same files come from snapshot.debian.org or the release mirror.
The reconcile refuses to activate live sources while any other global
validity or date-check override remains (find it with
`grep -rE 'Check-Valid-Until|Check-Date' /etc/apt`), or while an operator
source for those Debian suites turns off signature or replay checks with
`trusted`, `check-valid-until`, `check-date`, or an `allow-*` option. If that
step fails, the stack update still stands and the updater exits non-zero; fix
the reported apt problem and run `plebian-os-update` again. Machines on
0.1.7-0.2.0 stay on the snapshot until they reach 0.2.2 one release at a time.

Which `sources.list` counts as the installer's. Images built with the
installer digest record (`/etc/plebian-os/installer-sources.list.sha256`,
written by a Debian Installer finish hook after the installer's last edit)
retire only those exact bytes. Earlier 0.2.2 development images carry no record
and are recognised by their complete generated layout: the two
`snapshot.debian.org` `trixie-updates` and `trixie-security` lines the snapshot
generator writes for the install timestamp in `/etc/plebian-os/build-info.env`,
plus only the plain `trixie` entries for that same snapshot. The same step also
repairs a development machine whose earlier live switch had put that file back
as its active `sources.list`. To keep a `sources.list` of your own that would
otherwise match, add this exact line anywhere in it:

    # plebian-os: keep

A file containing that line is never retired, restored as yours, and left in
place on every later update.
Machines upgraded from 0.2.1 keep the previous Waydroid first-use helper, which
installs the closure's exact `weston` version, until they are reprovisioned.

`unattended-upgrades` applies `trixie-security` updates daily and never
reboots; install point releases with `sudo apt update && sudo apt upgrade`. To
opt out, set `APT::Periodic::Unattended-Upgrade "0";` in a later file such as
`/etc/apt/apt.conf.d/99local`.

After a machine has left the snapshot, `plebian-os-select-closure --rollback` to
a release older than 0.2.2 is refused: that release's updater accepts only
snapshot indexes and exact package versions which security updates have
superseded.

## Failure and rollback contract

Before its first mutation, the updater must snapshot the selected source
commits, deployed OS/Pleb files, engine generation and stamps, release-control
configuration, and every setting a migration will rewrite. If any fetch,
validation, build, install, migration, health check, or restart step fails, the
machine must select the exact previous coherent stack and configuration again.

Downloaded git objects, packages, and toolchains may remain after rollback when
they are additive and inactive; Debian security and point-release upgrades are
never rolled back. User data must never be removed as rollback
cleanup. The updater must report recovery material it could not restore and
must not report success until the outer transaction commits.

The selected `kilix-mpv` package is part of this transaction. Its download is
bounded and checked against the release SHA-256, exact size, version and launcher
source pin. The root helper accepts only the named player/launcher payload and
licence documents, with no maintainer scripts or replacement of system mpv.
Before installation it saves the previous package, or records that no player
was installed; failure restores that selection before restoring the OS helpers.
Verified archives are retained under `/var/lib/plebian-os/mpv-runtime/packages`
for subsequent upgrades. A manually installed player needs its exact original
archive in that cache before an upgrade can guarantee rollback; a missing or
modified prior archive stops the update before changing the player. Added Debian
dependencies follow the existing additive-package rollback policy above.

## Release gates

For the 0.2.4 fresh-install baseline, verify the exact installer on BIOS
and UEFI, sign in to the packaged desktop and test package recovery from
a separate backup. Record the installer identity, package versions,
retained settings and recovery results in the provenance. Record any
0.2.3 conversion or update of an earlier 0.2.4 test build separately.
Neither proves an adjacent upgrade or rollback.

### Supported upgrades

For a supported upgrade, publication must wait until the previous published
release has been installed from the published image in a fresh VM and upgraded
using the documented installed-system path. That path must use the target
release's selector and the updater it installs, with the target's immutable
release closure; it must not depend on an unpublished developer checkout. The acceptance run must:

1. verify the starting VM against the previous release's published hashes and
   exact coordinated commits;
2. create sentinels in user data, game/provider state, desktop state,
   `settings.conf`, and operator-owned session configuration;
3. exercise one induced mid-transaction failure and prove the old version,
   refs, runtime generation, settings, and sentinels are restored;
4. select the target closure with the target release's own
   `provision/plebian-os-select-closure.sh <x.y.z>`, run exactly as
   "Selecting a target closure" below documents, and confirm it reports every
   release-controlled key it moved; then perform the successful upgrade with
   `plebian-os-update --restart` — nothing privileged in between — reboot, and
   verify all coordinated version commands, refs, provenance, provider launches,
   and sentinels;
5. verify that release-controlled pins all moved to the target closure and that
   non-release-controlled choices did not; and
6. record the tested start version, target version, artifact hashes, exact
   commits, result, and any explicitly supported skip paths in the target
   release notes and provenance.

Passing a fresh-install test does not substitute for this upgrade test. If the
previous published image or its exact source closure cannot be reproduced, the
new release remains blocked until an equivalent immutable fixture is recovered
and documented.

## Operator procedure for source upgrades through 0.2.3

Release images keep exact refs in `/etc/pleb/session.env`. Beginning with 0.2.2,
plain `plebian-os-update` queries the published stable `vX.Y.Z` tags, selects the
highest version through that target release's own immutable closure selector,
and then runs the newly installed updater. While publication is pending,
`plebian-os-update --restart` may also proceed from a local unpublished candidate
when its annotated stable tag, release manifest, selected closure, and installed
selector/updater bytes all match exactly. The checkout HEAD is not part of this
check because closure selection reads the tag object without moving the checkout.
The updater binds that validated local tag object and commit for its own OS-layer
checkout, since the stable tag is deliberately absent from the remote during this
gate; component refs and ordinary OS updates still resolve through their remotes.
The selector records the OS pin as the tag's peeled commit in the installed
session, so the gate accepts that exact commit as equivalent to the annotated tag
while rejecting every other commit.
Development selections and mismatched candidates remain refused. The normal upgrade
is therefore one command:

```sh
plebian-os-update --restart
```

`--revalidate-current` is the explicit recovery/diagnostic escape hatch which
keeps the selected closure unchanged. A failed release query or selection is a
failed update; the command must never report success after silently remaining
on an older release. The handoff also clears release-controlled variables
inherited from the old graphical session before starting the target updater;
the new root-owned closure therefore wins even when the command is launched
from a Kilix pane created by the previous release.

The selection mechanism is `provision/plebian-os-select-closure.sh`, and the
copy executed during a release hop comes from the **target** release, not the
installed one: it reads
`releases/<x.y.z>.env` out of the published `v<x.y.z>` tag, so the pins are the
immutable ones that release was accepted with, whatever the machine is running
now.

### One-command release hop

For both an installed Plebian-OS image and a standalone `pleb install` machine,
the supported operator entrypoint is:

```sh
pleb update --to 0.2.3 --dry-run
pleb update --to 0.2.3
```

Substitute the published adjacent target release. `pleb update --latest` is
also available, but refuses when the newest tag would skip a published release
and prints the adjacent hop it accepts. `pleb update --show` reports the active
closure and each value's source file; `pleb update --rollback` restores one
prior closure and stack generation.

Pleb fetches the target's exact tag into a private bare cache, records the
remote tag-object identity, extracts that target's selector, and lets it perform
all manifest and component validation. For every component commit, the selector
refreshes a private mirror of the remote's advertised heads and tags and proves
the commit is reachable from at least one of them; fetch-by-SHA alone is not
treated as publication. The tags are unsigned, so the explicit
trust anchor is the tag object advertised by the configured HTTPS repository;
offline use refuses unless that exact object was recorded earlier. On an image,
Pleb then delegates to the target `plebian-os-update`. On a standalone machine,
it deploys no OS updater and applies only the component closure through Pleb's
checksummed preservation and rollback transaction. The standalone path needs
no `/etc/pleb/session.env`, Plebian-OS working checkout, or installed
`plebian-os-select-closure` / `plebian-os-update` command.

The explicit selector procedure below remains the image recovery/bootstrap
primitive. Normal operators should use the Pleb entrypoint so closure selection
and stack application share its outer lock and durable transition record.

### Selecting a target closure

Run this as the Pleb user on the installed machine — never through `sudo`; the
selector elevates the bounded installed-file writes it needs and refuses to run as root, as
`plebian-os-update` does. `$SRC` is the Plebian-OS source checkout the installed
system already uses; only its object store is read, so its working tree and HEAD
stay exactly where the updater expects them.

```sh
SRC="$HOME/.local/gpu_terminal/sources/plebian-os"
SEL="$(mktemp)"
git -C "$SRC" fetch --force origin 'refs/tags/v0.1.8:refs/tags/v0.1.8'
git -C "$SRC" show v0.1.8:provision/plebian-os-select-closure.sh >"$SEL"
bash "$SEL" 0.1.8
```

Substitute the target version throughout, including the fetch and `git show`.
Always execute the selector extracted from the **target** tag. The installed
release's copy may not know validation rules introduced by a newer manifest;
for example, 0.1.8's selector predates 0.1.9's exact uv pins and per-component
ancestry proof.

Beginning with 0.1.9, the selector is also the twelfth payload in the validated,
rollback-safe OS layer and is installed as `/usr/bin/plebian-os-select-closure`.
That installed copy provides `--show`, `--rollback`, and same-release
reselection. It is not a substitute for extracting a later target release's
own selector from that target's immutable tag.

The target selector verifies that its running bytes match that exact target
commit, then deploys both that selector and the target commit's updater while
it selects the closure. This is the first-hop bootstrap: an updater from the
previous release cannot know a system payload or final-provenance rule
introduced by its successor merely because it later replaces its own on-disk
inode. The recovery record therefore backs up `/etc/pleb/session.env`, the
installed selector, and the installed updater. A failed selection restores all
three immediately; `--rollback` restores each prior tool or removes it when the
starting image had none.

It validates the whole closure before it writes anything: a manifest which is
incomplete, malformed, still holds a placeholder, pins a branch instead of a
commit, half-pins an optional closure such as Kilix Voice, or declares a version
which disagrees with the release identifier or with the release commit's
`VERSION`, is refused and the refusal names what was wrong. It then reports every
release-controlled key it will move. It proves advertised-ref reachability for
every component root of the target closure, fetches each exact target without moving a
checkout, compares available installed identities, and announces `DOWNGRADE`
or `DIVERGED` per component;
a rising release number cannot hide a falling pin. It then proves the rendered
configuration changes nothing else. It prepares the exact target selector,
target updater, and new `/etc/pleb/session.env` beside their destinations before
replacing any of them. Either the complete selected set moves or none does; a
write that fails part way restores the previous session and both tools and says
so. `--offline` performs the same proof only when every target object, complete
history, and previously refreshed advertised-ref snapshot are already present
locally.

Useful before and after — `SEL` being whichever copy of the selector the block
above put in your hands:

```sh
bash "$SEL" 0.1.8 --dry-run   # substitute the target version
bash "$SEL" --show            # the closure this machine has now
bash "$SEL" --rollback        # put the previous closure back
```

The previous `/etc/pleb/session.env` is saved under
`/var/lib/plebian-os/closure-rollback.<timestamp>.*` with a record of the closure
that replaced it, so `--rollback` is available until the upgrade is committed and
afterwards. `--rollback` restores the newest record not yet restored, by its
`<timestamp>` (UTC, to the second). A selection names its record at least one
second after every existing record, so two selections within one second still
roll back in order; the time it actually ran is `at=` in the record's `meta`. If
two unrestored records share the newest second (written by a selector before
0.2.3, or by two selector runs at once), or a `closure-rollback.*` entry has no
second in its name, `--rollback` refuses and restores nothing; select the release
you want explicitly instead (`pleb update --to <version>`). Keep `$SEL` until the upgrade has
succeeded as an independent recovery entrypoint, then `rm -f "$SEL"`.

Do not assemble pins from several releases or run a bare privileged provisioner
between closure selection and the updater. Back up irreplaceable personal data
even though preservation and rollback are release requirements.

### Untagged development transaction

On an owned development fixture, `--development-commit <40-character SHA>`
selects the manifest and tools from one exact source commit without creating or
fetching a release tag. This explicit diagnostic option retains the normal
origin, manifest, component ancestry, running-tool identity and atomic recovery
checks. A branch, shortened hash or annotated-tag object is refused. Offline
selection still requires the exact objects and complete component histories.

Use a reviewed source commit available from the configured origin and extract
that commit's own selector. Run from a fresh login or SSH session so an earlier
graphical session does not supply stale release-variable overrides.

The online selector refetches the exact object so a cached local commit cannot
hide its absence from the origin. A failed fetch leaves the selection intact;
use `--offline` explicitly when remote availability is not being checked.

For example:

```sh
DEV_SRC="$HOME/.local/gpu_terminal/sources/plebian-os"
DEV_COMMIT='REPLACE_WITH_REVIEWED_40_CHARACTER_COMMIT'
DEV_SEL="$(mktemp)"
git -C "$DEV_SRC" fetch --no-tags origin "$DEV_COMMIT"
git -C "$DEV_SRC" show "$DEV_COMMIT:provision/plebian-os-select-closure.sh" >"$DEV_SEL"
bash "$DEV_SEL" 0.2.2 --source "$DEV_SRC" --development-commit "$DEV_COMMIT" --dry-run
bash "$DEV_SEL" 0.2.2 --source "$DEV_SRC" --development-commit "$DEV_COMMIT"
plebian-os-update --revalidate-current --restart
```

Replace the commit placeholder and target version together. The selector
labels the operation as development and records
`selection_kind=development-commit` and `release_acceptance=not-claimed` in its
recovery metadata. The explicit updater option keeps the selected development
closure instead of querying published releases. `--rollback` restores the
previous selected environment and both tools through the existing recovery
path. No privileged provisioner belongs between selection and the updater.

Retain the original fixture/media identity, starting and target commits,
sentinels, induced failures and results as development evidence. This path does
not satisfy the required adjacent upgrade from the previous published image,
qualify a feature or authorize release publication. The normal release path
continues to resolve the target's immutable release tag.

### A local release tag can be stale, and `--offline` will trust it

The online path fetches the target tag with `--force`, so a tag that moved on the
remote is refreshed before use. **`--offline` does not.** It resolves
`refs/tags/v<x.y.z>` straight out of the local object store, so if that tag was
fetched earlier and has since moved — or was installed from a bundle — the
selector will validate and select the **old** closure without saying anything.
The version string matches, the selection succeeds, and the machine lands on
bytes nobody intended.

`v0.2.1` was force-moved during its release, so any checkout that fetched it
before the move holds a different commit under the same name.

Before selecting a closure on a machine that has seen this tag before, refresh
it explicitly:

```sh
git -C "$SRC" fetch --force origin 'refs/tags/v<x.y.z>:refs/tags/v<x.y.z>'
git -C "$SRC" rev-parse "v<x.y.z>^{commit}"   # compare with the published commit
```

If you are using `--offline` deliberately because the machine has no network,
verify that second command against the release's provenance record before
trusting the selection.

### Precondition: every source checkout must be clean

`plebian-os-update` refuses to start unless each source checkout it manages has
no local changes, and **untracked files count**:

```
[plebian-os] kilix checkout at <dir> has local changes; refusing a whole-stack
update whose rollback could overwrite them
```

One stray untracked file — an interrupted build, a debug file, a copied log — is
enough, with no tracked modification anywhere. The refusal is deliberate: the
update's rollback restores checkout positions, and it will not risk writing over
something it did not put there.

Check before selecting a closure, not after:

```sh
for d in "$HOME"/.local/gpu_terminal/sources/*/; do
    [ -d "$d/.git" ] || continue
    printf '%s %s\n' "$(git -C "$d" status --porcelain \
        --untracked-files=normal --ignore-submodules=none | wc -l)" "$d"
done
```

**Move such files out of the checkout; do not delete them.** They are yours, the
updater is refusing precisely so they survive, and deleting them to get the
upgrade moving throws away the thing being protected.

Note that this is the OS-layer whole-stack updater. It is a different mechanism
from `pleb update`, whose own handling of untracked files and development
worktrees is described in the release notes and does not apply here.
