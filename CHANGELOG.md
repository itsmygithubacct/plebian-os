# Changelog

All notable changes to Plebian-OS — and its coordinated
pleb / kilix / kilix-95 release — are recorded here. The stack uses a single
shared version across all four repositories (see [RELEASING.md](RELEASING.md)).

## [0.2.4] — 2026-12-25

- Update explains how to repair packages and recover data from backup.
  For missing settings, check the manifest for the installed release.
- Preview on an installed desktop now reports the packaged setup and
  automatic login plan. The installer includes `startx` and records the
  first-use dictation settings. Install checks them before changing
  packages when first-use dictation is enabled.
- Offline login includes the Kilix Voice read-aloud tools, eSpeak NG and
  the six-model catalogue. The installer checks the source against the
  image and leaves dictation activation to the user. Pleb passes the six
  speech settings to Kilix at login.
- The installer ISO is smaller. It carries each model and voice file once,
  inside the image package, and stores repeated Debian packages once. The
  Paradee voice is installed ready to use, so its Python wheels are no longer
  on the disc.
- Ollama 0.40.16 replaces 0.32.14. The disc carries the CPU and Vulkan build.
  On a machine with NVIDIA's own driver, `sudo plebian-os-install-ollama-cuda`
  downloads the CUDA build of the same version (607 MB) and Ollama then uses
  it. `--remove` goes back to the build from the disc.
- Converting an installed 0.2.3 machine with `plebian-os-convert-0.2.3` now
  leaves the packages in charge. Before, it reported success, but the next login
  still started the 0.2.3 checkouts and the engine built from them, every later
  apt command ended with an error, and the login screen had no wallpaper. The
  checkouts and their commands are kept in
  `~/.local/gpu_terminal/sources-0.2.3`, also when that folder is on another
  drive than your home. Settings you edited in `/etc` stay as they are, and the
  files it removes from `/usr/local` are kept in
  `/var/backups/plebian-os-0.2.3`. It stops before changing anything if
  `/etc/pleb/session.env` or your own `session.env` names the checkouts in a
  form it cannot change. A stopped conversion can be run again.
- Each login starts one desktop. Before, a login after `kilix power logout` or
  after closing the whole Kilix window also reopened the desktop of the earlier
  login, so every such logout added a Kilix 95 tab. Your other panes still come
  back. Save your work in Kilix 95 before you log out: the next login ends the
  old desktop, with any text you did not save.
- A session ends the services it started when you log out or shut down. Before,
  one that had ended early could keep the others running.
- `plebian-os --version` and OS control show the versions of installed packages.
  Before, a machine installed from packages listed every part as "not present".
- First setup prepares the packaged Kilix 95's caches, so its first start is
  faster. Before, installs from the disc skipped this step.
- On a machine installed from packages, graphical apps that a script or a coding
  agent starts open in a Kilix tab, as they did in 0.2.3. Before, only commands
  typed in a pane did, because a setting named a checkout that is not there.
- Typing the command of a graphical app opens it in a Kilix tab also when the
  command is a link to the program that its menu entry starts, as with
  Telegram's own download, and for a well-known app that you installed after
  login. Before, these opened as plain windows. Other apps installed after login
  open in a tab from the next login on. Tools that answer the shell, such as
  `zenity` and `xev`, still run directly.
- An app's tab waits up to 30 seconds for its window manager, not 5, so apps
  also open on a slow or busy computer.
- First setup no longer stops on arm64 at four parts that exist for amd64 only.
  It says which it skips: the Ollama runtime of the disc and the speaker
  separation converter. There is still no arm64 image. The settings of this
  release name amd64 downloads, which first setup refuses on arm64, so a board
  needs its own values for them.
- Browsers and other graphical apps open again from a pane that was already open
  when Kilix restarted. Before, the launch failed with "Failed to connect to
  unix:@kilix-..." until you opened a new tab.
- The same holds for the Kilix connector of a coding agent, `kilix-panes`,
  `kilix-switch`, and `kilix browse`, `mux`, `speak`, `screensaver`,
  `screen-size` and `desktop`. "This pane" is now the pane's number in the new
  terminal. A Codex shared server still cannot tell which pane a request came
  from. If the server itself outlived the restart, the connector can only list
  panes and tabs, and names `codex --no-daemon` for the rest.
- Codex can list your panes. Plain `codex` runs its commands in a shared server,
  and `kilix panes list`, `kilix pane list`, `kilix ls` and
  `kilix agent-control list` all refused to run there. They now show the Kilix
  that every open Codex pane is in; `kilix panes list` includes the last messages
  of coding agents. They still refuse when Codex is open in two
  running Kilix, in tmux, or anywhere outside Kilix. Reading a pane or using one
  still needs `codex --no-daemon`.
- Open panes keep their pane commands when an update or a rebuild replaces the
  pane broker with an identical one. Before, `kilix pane`, `kilix panes` and
  messages between agents refused in every pane that was already open. A changed
  broker still needs a new tab.
- Pane numbers start again when Kilix restarts, so an old number can belong to
  another pane. In a pane that outlived a restart, `kilix-needle`, its connector,
  `kilix-panes` and `kilix-switch` refuse a pane number until you run
  `kilix panes list` there. Not checked are a tab named by its place, such as
  "go to tab 3" or "rename tab 3" (closing one is), and a log read that names a
  Kilix instance. These commands do not check numbers, so list again before you
  give one: `kilix panes`, `pane`, `tab`, `focus`, `watch`, `agent-control`,
  `agent-message`, `pty pane` and `transcript clean --pane`.
  `kilix speak --pane` does not work in such a pane.
- Camera Recorder is version 0.2.4 instead of a November commit. It checks
  camera certificates, exports any stretch of kept footage, cuts clips across
  recording segments and can publish events to Home Assistant. It is still
  downloaded and built only when you first ask for it.
- A camera you add to Camera Recorder now records video and sound all the time
  while the recorder runs, and the recordings are kept for 14 days. Before, a
  new camera did nothing until you set it. Cameras you added earlier keep their
  settings. `kilix nvr set NAME audio=off` leaves out the sound, and
  `record=off` keeps no footage.
- Camera Recorder and Camera Viewer refuse an `rtsps://` camera whose
  certificate no public authority signed, such as a camera's own certificate.
  That camera now needs `tls_pin`, `tls_ca` or `tls = insecure` in
  `cameras.conf`. The previous version of either program rejects the whole file
  when it finds one of these settings. The [0.2.4 notes](releases/0.2.4-notes.md)
  give the order for an update.
- Camera Recorder builds on a machine installed from the ISO. The desktop now
  installs the SQLite, OpenSSL and libpng development files, and the disc
  carries them. Before, the build stopped because `sqlite3.h` was missing.
- A new Codex pane is reported ready before its first message, and Kilix reads
  the session logs current Codex versions write.
- A packaged install now installs the models the disc carries. First boot
  takes the default bundle, Basic Pitch, Demucs, Paradee, its English language
  data and the page OCR models from the disc, downloads none of them, and
  verifies them. On an offline machine this waits for the first connected
  boot. Before, the files stayed unopened in `/var/lib/plebian-os/payloads`.
- Kilix shows a camera widget when it detects a camera. Right-click for
  details, device selection, a local preview or the administrator switch
  for camera access across apps. The setting survives reboot and hotplug.
- The desktop installs Debian fprintd, and the installer disc carries that
  daemon with libfprint, libgusb, and libusb (4 packages, 520148 bytes, snapshot
  20261116T000000Z). Kilix fingerlock still asks before it installs anything
  that is missing, and it still requires a real reader, an active seat, and
  polkit approval. The fingerprint PAM module is not installed, so login
  authentication stays on the passphrase. A machine with no reader still fails
  `kilix fingerlock doctor`.
- The desktop depends on unzip so the voice installer can extract a pinned
  speech library and model archive on an offline install. The installer disc
  carries unzip 6.0-29+deb13u1. The libraries it needs are already in the
  base system. Larger speech models stay a separate, consented download.
- The desktop depends on ffmpeg so dictation can decode and chunk audio on
  an offline install. The installer disc carries ffmpeg 7.1.5-0+deb13u1 and
  the eight packages apt still adds for it.
- The desktop installs what Kilix's local models need to build llama.cpp on
  first use: build-essential, CMake, pkg-config, rsync, glslc, the Vulkan and
  SPIR-V headers, and OpenBLAS. The installer disc carries them (56 more
  Debian packages, 91 MB; about 435 MB installed), and OpenBLAS now provides numpy's
  BLAS and LAPACK in place of the reference libraries. Checkout installs get
  the same set in the build toolchain group.
- EnCodec model preparation is optional on 0.2.4. Model Setup and Media
  Player offer the model for the selected profile and show the shared
  converter download (228.0 MiB on amd64). First boot ships the installer.
  The OS updater refreshes the converter after an explicit request.
  Prepared models play offline through Amp's native decoder.
- First boot and upgrades share one EnCodec runtime between the 24 and 48 kHz
  converter commands. Upgrading the previous two-runtime installation offline
  freed 1.15 GB on amd64 and 809 MB on arm64. On a provisioned 20 GiB amd64
  VM, fresh installs from the original download and the compact archive
  each started with 2.20 GB available and left 1.03 GB free. A blank 20 GiB
  amd64 VM installed from 0.2.3 media with the candidate converter completed
  first boot with 6.38 GB free. Before and after provisioning, a new user
  selected both system commands with Kilix `0.2.3+packaging7` without a build.
  First boot now downloads the published compact archive (239 MB on amd64,
  173 MB on arm64).
- The installer carries Kilix, Kilix 95 and Pleb 0.2.4 with the matching
  engine, Amp, TUI Utils, Needle and Content packages. The desktop installs
  Ask, its runtime dependencies and the docked Media Player from the disc.
  Ask offers its optional command model on first use. On older desktops with
  a Kilix checkout, first boot can still install Needle from the catalog when
  the Needle package is missing.
- Closure rollback now selects the most recent snapshot when two releases
  were selected within the same second. That checkout behaviour is not the
  packaged update path.
- Kilix pins kilix-llm `26454b16`: llama.cpp v1.0.0, draft-and-judge, the
  model catalogue and the llama.cpp updater. PuzzLLM offers the harness choice.
  `releases/0.2.4-notes.md` describes them.
- On a packaged installation, `plebian-os-update` says recovery is apt
  remove and reinstall, and that an interrupted install is recovered with
  `dpkg --configure -a`. It does not run that command and it does not offer
  a frozen-suite rollback.
- A root-owned `/etc/plebian-os/ollama-runtime-host-managed` file tells the
  provisioner and the updater to leave that machine's Ollama runtime alone.
  A symlink is ignored.
- The desktop image pins neuronte-v2 2.7.0
  (`7bdafd9c9d9d152b27beb03ddd0f3b025fe0915e`). Installer splash, banners and
  the desktop wallpaper are the drawings made from that face. `0.2.3.env`
  keeps the commit 0.2.3 published.

## [0.2.3] — 2026-11-16

Final release. See [releases/0.2.3-notes.md](releases/0.2.3-notes.md) for
install and upgrade instructions (including `pleb update --to 0.2.3` for
release-candidate machines), known issues and the 0.2.4 deferrals. The
entries below run newest first, from the final back through RC1.

- Wait for the dpkg lock instead of failing. Another package manager
  (`unattended-upgrades`, `apt-daily`) can hold it for minutes. The native
  runtime now retries its `lock-frontend` and `lock` takes for up to 600 s,
  names the holder once when it starts waiting, never signals it, and does not
  charge the wait to its work limit; on timeout it stops with nothing changed.
  Every `apt-get` in the provisioner, updater, dependency installer and Qt and mpv
  helpers carries `-o DPkg::Lock::Timeout=600`.
- Document the early-drop recovery: a hop marker left in phase `selecting`.
- Let a failed first boot roll back completely. The provisioning transaction
  now protects every module Pleb 0.2.3 installs under `/usr/local/lib/pleb`
  (`displays_gui.py`, `screenlock.py`, `screenlock_gui.py`) and the
  notification centre. Without them the rollback could not remove the
  directory, reported itself incomplete and kept its recovery data. The test
  that ties this list to Pleb's module list now reads the 0.2.3 pins.
- Make an interrupted release hop recover. `plebian-os-select-closure
  --rollback` waits (up to 30 minutes, status 13 on timeout) while an update is
  still running, so its restore lands after that update's own rollback. A repeat
  of a rollback answers "already rolled back" from the hop's own record and never
  restores an older one; a changed closure gets its own refusal. After a
  finished rollback, or where an interrupted selection replaced nothing, it
  settles the hop marker a dropped driver left in the Pleb state directory
  (image only, matching tag object, phase `selecting` or `selected`, no retained
  failed rollback), so a 0.2.2 Pleb's plain `pleb update` is not blocked. Its
  rollback messages are also appended to `update.log` (`plebian-os-select-closure:`).
- Survive a hung-up terminal: the selector and the updater no longer abort on a
  message they cannot print, and the updater points a dead terminal's
  descriptors at `/dev/null`. The next update, and `--recover-interrupted`, name
  a retained failed rollback and print the commands to remove it. The updater's
  advice names `pleb update --rollback` instead of a bare selector rollback.
- Pleb: a hangup is deferred like Ctrl-C and SIGTERM in every `pleb update`;
  hop-marker recovery falls back to the recorded closure when the selector has
  nothing left to roll back; the update lock is handed to the reconcile on an
  image and on a standalone machine, and a failed reconcile names the command to
  run; the rescue terminal takes typing at once (`xterm -name pleb-recovery`, one
  Openbox rule, `xdotool`, now in Pleb's package list and the recorded copy).
- The release acceptance check requires no `release-hop` record after a
  rollback: Pleb keeps one generation, so a record from an earlier hop is not
  restored.
- Kilix: the model wizard asks only for an install confirmation on a notice
  licence, and the per-Ask verification record is no longer printed.

- `--rollback` restores the last selection even when two selections land
  in one second (a release candidate and its final, back to back) or the
  clock was set back between selections made by 0.2.3 or later. It could restore the record from the selection before,
  which removed `/etc/pleb/closure.env`. A new recovery record is named at
  least one second after every existing one; when two records an earlier
  selector wrote share the newest second, rollback refuses, restores
  nothing and says to select the wanted release explicitly.
- Speak the whole Paradee utterance. Synthesis no longer stops silently at
  510 phonemes; it runs across bounded sentence and word windows (Kilix
  `fdb02036`, with a shared adaptive speech-timing estimator).
- Debian Go installs and upgrades keep working after trixie-backports
  replaces the selected upload: the exact package files are pinned and
  fetched from snapshot.debian.org or the release mirror when needed, and
  nothing is installed unless every file matches.
- First boot stops an attempt only after 20 minutes without progress, under
  one 5-hour ceiling; a stop waits for dpkg and lets the rollback finish, and
  each attempt repairs an interrupted package database first.
- A never-selected standalone Debian machine can make its first closure
  selection with `pleb update --to 0.2.3`, and a rollback or failed apply
  returns it to no selected closure. A Pleb at VERSION 0.2.1 runs a bare
  `pleb update` first.
- Record the selected release tag and tag object
  (`PLEBIAN_OS_RELEASE_TAG`, `PLEBIAN_OS_RELEASE_TAG_OBJECT`) so a later
  release candidate moves to its final on a plain update. RC9 machines move
  once with `pleb update --to 0.2.3`.
- Ask once at the first desktop login whether to turn on an SSH server; the
  default is No. `plebian-os-ssh-server enable|disable|status` changes it
  later. Upgrades install the helper but never enable SSH. Enable refuses,
  naming the accounts, while any account has the 0.2.0 starter password;
  every run reports the real state; a failed enable turns SSH off again; a
  half-installed openssh-server is held off; disable masks the generator
  sockets; and Kilix 95 asks before sudo.
- Stage the Waydroid first-use helper on fresh amd64 installs, as updates
  do, without installing Waydroid or downloading Android. A fresh install on
  arm64 and other architectures does not stage it; updates stage it on every
  architecture.
- Release updates keep working when an operator apt source such as NVIDIA CUDA
  is configured. Release installs and updates use a private Debian-only apt
  configuration, so operator sources, pins, `/etc/apt/apt.conf` and
  `apt.conf.d` snippets do not apply to release packages, and
  operator-installed packages are never removed. A proxy set in apt.conf
  (`Acquire::http`, `https` or `ftp` `::Proxy`, including per-host `DIRECT`)
  is carried after validation, including an authenticated proxy, and is
  never printed; a `Proxy-Auto-Detect` program is never run. With the Debian
  archive unreachable, a release install or update stops instead of
  continuing on stale package lists, and turning SSH on stops if any Debian
  source cannot be read.
  Plebian-OS's own Qt runtime pin is kept by exact file name, and in release
  mode the Qt runtime is verified after the dependency step, which stops if
  the check fails. In release mode, Pleb and Kilix refuse a missing package
  by name instead of installing it from the system apt; an `apt-mark hold` or
  a second-architecture install counts as installed.
- Accept an Ollama carrier path that contains a backslash or a newline
  (0.2.2 known issue 8); size and SHA-256 checks are unchanged.
- Say `interrupted; rolling back` on an interrupted update and keep the
  updater's own `update.log`; remove packages the interrupted transaction
  that appeared during a package step when that is safe; recover an interrupted same-tag reselect
  without restoring an older closure.
- QEMU manager: refuse a private-group directory when membership lookup is
  partial, the account files are not regular or not read whole, names are
  duplicated, or the DynamicUser peer cannot be verified or is not root
  (kilix-tui-utils `bd1999bd`).
- Kilix Ask uses its grammar until LFM2 is installed. The first interactive
  `kilix ask` and the model wizard offer the LFM2 download (delivery v10,
  deduplicated runtime libraries, same weight); the ISO no longer bundles
  it. The five recorded Ask grammar gaps are fixed (kilix-needle `bcef7e17`).
- Install the slim Neuronte v2 set (`629ee1d2`) with a stall-based fetch and
  its own `neuronte-v2` component cache; Kilix 95 reads the v1 faces and
  flame and lays text with packed mask calls.
- Download the default-models bundle from the release-independent
  `default-models-0221` tag instead of the `v0.2.3-rc1` prerelease. Same
  bytes and SHA-256.

- Make Kilix Ask's LFM2 command model a first-use download. The image no
  longer carries the command-model archive (the remaster neither needs nor
  copies it, and the preseed no longer copies `model-archives`), and neither a
  fresh install nor an upgrade downloads, stages or installs it. Kilix Ask
  uses its grammar until the model is installed and offers the download on
  the first interactive `kilix ask` and on the model wizard's Local
  Workflows / Kilix Ask page. The pin moves to delivery
  `lfm2-kilix-commands-20261115-v10` (same weight `20261106.9` and runtime
  build; ten duplicate runtime libraries omitted; new modified-model notice
  `ad951c96`). A machine with delivery v9 installed and covered gets v10 from
  those files in the desktop-user upgrade step, with no download and a notice
  receipt that claims no agreement. That step runs unattended, shows nothing,
  and prints where the installed terms are. Anything missing or different, a
  partial v10 directory, a full disk, a refusing receipt store or installer,
  or a Kilix whose catalog selects another delivery installs nothing, leaves
  no receipt behind and never fails the upgrade. `stage-command-model.py` stays, as a
  step that changes nothing, because an earlier candidate's updater still
  runs it. The compliance carrier describes LFM2 as
  `first-use-upstream-download`; the validator refuses the retired
  `bundled-command-model-archive` mode and a set
  `PLEBIAN_OS_COMMAND_MODEL_BUNDLE`.

- Select Debian's current trixie-backports Go package
  `1.27.4-1~bpo13+1` for the Kilix engine build. The archive no longer
  serves `1.27.3-1~bpo13+1`, so installs and upgrades stopped at the Go
  step and restored. Attach independent reviews of OS `0007c491` and
  their receipt; preserve earlier receipts and review records with
  their original source scope.

- Isolate the Neuronte rollback fixture from installed host settings
  and unrelated component snapshot operations. Attach independent
  reviews of OS `b226c490` and their receipt; preserve earlier
  receipts and review records with their original source scope.

- Align installed qualification instructions with the existing Vosk
  catalogue licence route and selected model inventory; correct the
  standalone wallpaper test for the current packaged artwork. Attach
  independent reviews of OS `fca36425` and their receipt; preserve
  earlier receipts and review records with their original scope.

- Preserve the distribution's verified local Go compiler through the Kilix
  engine build, avoiding an unexpected download of an older compiler.
  Attach two independent delta reviews of OS `b72655d6` and their receipt;
  preserve prior receipts and review records verbatim under their original scope.

- Select the reviewed Zell four-room and theater payload, with native playback,
  browser hold controls and preservation of the displayed frame after rejected
  media opens. Wait for queued private-bus activation within its existing
  deadline while retaining identity and placement checks.
- Attach the two independent delta reviews and their receipt for SDK/Zell
  successor OS `ecb5d279`; preserve earlier receipt and review records
  verbatim with their original source scope.

- Attach two independent reviews and the acceptance receipt for RC9 carrier
  `de2ff296`, preserving their exact source scope and unchanged model bytes.

- Ask for a default desktop on first login, with Kilix 95, IceWM, Kilix TUI
  and zell (RPG Desktop) as the primary choices. Save the answer for later
  sessions and support zell through the normal desktop provider commands.
- Stack notifications in one window that expands and retracts downward.
  Clicking each cat invokes that notification's pane action directly.
- Verify the provisioned `ask` alias accepts quoted and unquoted questions.
- Install pinned Kilix Secrets on upgrade with rollback; close the abandoned
  parent race in early release hops. Include reviewed X11 scroll fixes,
  pinned icon glyphs, and complete writes for the desktop letter cache.

- Preserve two independent RC9 carrier reviews, both ship with known issues,
  and their original receipt. Carrier `d5dd1a40` binds content `b861d44`
  and licence `596ada2`; model artifacts and licence records remain unchanged.
  The records state their exact source scope and do not qualify an RC9 image
  or the later `de2ff296` carrier selected by the log fixes.

- Select merged PDF Conversion `873f3298`, retaining OCR and batch path
  confinement with complete dependency notices. Plain pane close now reaps
  stopped and detached descendants. Debian Go reconciliation supports
  restoring the release pin after a newer package was installed.

- Restore **Close pane** in the coding-session close dialog. Closing no
  longer requires a successful rollout-log lookup or recovery handoff.
  Log recovery, background-to-tmux, and cancel remain separate choices.

- Ship Paradee 8M as the fresh-install system voice, with its int8 ONNX,
  `config.json`, Apache-2.0 text, the `en_core_web_sm` 3.8.0 wheel and a
  hash-locked Python wheelhouse in the image. Provision installs those bytes
  offline and does not download them. An existing voice selection is left
  unchanged, and Female-02 stays installed.
- RC8 creates the Paradee interpreter with `python3 -m venv --copies`, stages
  and checks the Apache-2.0 text before install and synthesis, and ships the
  espeak-ng 1.52.0 source plus the espeakng-loader MIT text for the bundled
  `libespeak-ng`. The 0.2.3 carrier names both image models as
  `image-offline-model`. Carrier `62d0c800` binds kilix-content
  `db463a7` and kilix-license `596ada2`. Two seats reviewed carrier
  `62d0c800` and both say ship with known issues.
- Upgrading a machine installed without the Paradee and `en_core_web_sm`
  archives, such as one installed from 0.2.2, no longer stops at
  `required image model installation failed`. As root, the updater
  downloads:
  - the pinned Paradee ONNX and `config.json`;
  - the Paradee wheels the lock names. Those wheels include the
    `en_core_web_sm` wheel, downloaded once.

  That is 150,535,592 bytes. It builds the same archives with the image's
  builders and checks each
  against its image pin before placing it where the image would have. A
  failed download changes nothing, and the next upgrade tries again. A
  fresh install still never downloads them. The same failure had kept
  the page OCR models from that upgrade path.
- The root Paradee step runs under umask 0022, so a 0077 umask kept by
  sudo no longer leaves `/usr/lib/kilix/paradee` and `/usr/lib/kilix/pd`
  root-only, which the desktop user cannot read. It also makes a runtime
  that an earlier run left root-only readable again. A runtime that is a
  symlink, or holds one in place of its own directories or files, is
  refused before anything is downloaded, written or chmodded. An upgrade
  downloads the `en_core_web_sm` wheel once, not twice.
- An upgraded machine now also gets the espeak-ng 1.52.0 source and the
  espeakng-loader texts under `/usr/local/share/doc/plebian-os/espeak-ng`,
  as a fresh install does. The source is downloaded and checked against
  its pin. A failed download leaves only the source out, and the next
  upgrade tries again.
- Install Debian's Tesseract (`tesseract-ocr`, `tesseract-ocr-eng`,
  5.5.0-1+b1 with language data 4.1.0-2) on the Debian-installer path and
  in `install-deps.sh`. kilix-pdf-conversion 0.4.0 uses it for page OCR,
  beside RapidOCR with the PP-OCRv6 small models. This adds five packages,
  about 23 MiB installed. Tesseract is Apache-2.0.
- Ship PDF Conversion's page OCR models in the image:
  `pp-ocrv6-small-det` and `pp-ocrv6-small-rec`, PaddlePaddle's PP-OCRv6
  small text detector and recogniser as ONNX. The owner determined
  Apache-2.0 for both on 2026-11-10. Neither Hugging Face repository has a
  LICENSE file, so each archive carries Debian's Apache-2.0 text. The two
  archives are 31,232,000 bytes. A fresh install installs both offline into
  the content root. An upgrade on a machine without the archives downloads
  the same files from the pinned revisions. Both models install whether or
  not Playalong's models were declined. They are outside the voice carrier,
  like Demucs. Kilix `b77e49b` moves its kilix-content gitlink to `32722d0`.
  That commit catalogues both models and selects kilix-pdf-conversion
  `2cff8ff`, which adds page OCR. Kilix 95 is `f8f58c9`, and kilix-license
  is `596ada2`.
- Kilix 95 `f8f58c9` expects a NumLock keypad digit to type in kilix
  browse. Its workflow still names Kilix `f0f3639b`. Two seats reviewed
  that commit and both say ship. The plebian-os pin of it has no seat
  review yet.
- Ask answers a question Needle finds no job for with the catalog's
  `qwen3.5-4b` through the local Ollama, when the model sizer says it fits
  (Kilix `f0f3639b`). The answer is labelled as a model answer, and the
  model never acts. No model ships in the image. `kilix models install
  qwen3.5-4b` shows the licence and asks for agreement, and
  `kilix ask --model-answers setup` registers the verified install with
  Ollama. Kilix's kilix-content gitlink stays at `32722d0`, so Needle stays
  `30ee74fe` and the carrier is unchanged.
- Kilix `b3719704` points Bonsai at `5fd3ef95`. Loading a Bonsai image
  checks out the pinned kilix-content gitlink when that checkout is empty,
  instead of reporting that the content API is unavailable. Kilix's
  kilix-content gitlink stays at `32722d0`.
- Kilix `755f1123` installs a model the first time a command calls it.
  The licence screen is shown, and a decline installs nothing. Bonsai
  moves to `124d9a4e`, which does the same for a missing runtime. The
  kilix-content gitlink stays at `32722d0`.
- Kilix `2cb82cf6` installs Paradee the first time a terminal calls it
  and the image copy is absent. The licence screen is shown, and a
  decline installs nothing. The wizard's default-voice check stays a
  verify. The short-path interpreter stays the image copy. The
  kilix-content gitlink stays at `32722d0`.
- Kilix `fafc0a14` installs Bonsai weights, a named Qwen voice,
  Female-02, YAMNet, YOLOX, Playalong, PDF conversion, and Pocket weights
  the first time a terminal calls them. The licence screen is shown, and
  a decline installs nothing. Status, doctor, and listing stay read-only.
  Bonsai is `48e18c7`. The kilix-content gitlink stays at `32722d0`.

- Follow published RC7 (`b7e7e0d3`) with an RC8 candidate. kilix-llm
  `93f2202b` refuses `pull` of `qwen-0.8b-no-loop-02` and builds without
  llama.cpp's web UI. Kilix Avatar `202f03cd` names `kilix models install`
  when that file is missing. Kilix is `f93c100c` and Kilix 95 is `e54c186`.
  Ask answers a closed sum and the closed machine readings directly.
  An integer sum prints in full, a conversion keeps its unit, and "and"
  is addition except inside one hundred. A written thousand, million,
  or billion still reads as that number. `kilix ask --repl` stays open
  until exit, quit, or the end of input, including a final line with no
  newline. How-to search calls the installed help program. A wifi
  question uses wifi devices only. A temperature down to -100°C is a
  reading. The numeric keypad reaches Chromium in a `kilix run` pane.
  Ask also answers dates and other clocks, facts about this computer,
  unit conversions, text and status-code questions, and dice directly,
  and "what can you do?" lists them. Courtesy around a request is ignored.
  kilix-content `c7aaac12` selects Needle `30ee74fe`. Its parent
  `f9ba621e` merges the Paradee catalog `543e4673` into
  the download-interrupt fix `dfcda81b`. The image carrier `81994103`
  binds that content commit. The local tag `v0.2.3-rc8` does not name
  this commit, and RC8 acceptance is not claimed.
- Configure Debian's `<codename>-backports` archive in
  `plebian-os-debian-backports.sources` whenever live Debian sources are in
  use, and remove it while apt is pinned to a snapshot. Apt's default
  priority leaves the suite unselected. Release apt provenance accepts that
  suite only from `deb.debian.org/debian`. RC8 selects Debian Go
  `1.27.3-1~bpo13+1` with authenticated apt package indexes and package
  verification. Upgrades reconcile Go even without an engine rebuild.
- Offer the optional chat model `qwen-0.8b-no-loop-02`, a modified
  Qwen3.5-0.8B GGUF that loops less often in thinking mode, through kilix-llm
  (RC7). The model wizard downloads it from the kilix-llm release of the same
  name under the standard licence policy; its Apache-2.0 and CC BY 4.0
  components are owner-approved. Published RC7 installs kilix-llm
  `ba4eaca3` (launcher and shallow pinned llama.cpp source, nothing compiled),
  and Kilix 95 then offers LLM Chat and Kilix Avatar entries for the model.
  Their first start builds kilix-llm's CPU runtime once and keeps only its
  `bin/`, about 25 MB. Published RC7 pins Kilix `55d7ea2a`, kilix-content
  `b0c6f650`, kilix-license `2737f321`, Kilix 95 `a9f28965` and Kilix Avatar
  `c06f6aec`, each the RC6 pin plus that change. The regenerated
  model carrier `42b6956b` changes only its interface refs from the RC6
  carrier `4fdbffce`; two independent seats reviewed it (ship with known
  issues, listed in the 0.2.3 follow-ups).
- Pin Go 1.27.3 (go.dev, both architecture hashes) for the Kilix engine build
  in place of 1.27.0 (RC7); 1.27.2 and 1.27.3 are security releases. Fresh
  installs build with it. Upgrades keep the Go they have until the engine is
  rebuilt, which RC7 does not require.
- Kilix `beb39587` selects kitty-pty-broker `a5a5f2d3`. A pane's broker now
  reaps the processes its shell orphans while the pane lives, instead of
  leaving each one a zombie until the pane closes; long-lived agent panes had
  accumulated about 20,000, which every process scan then paid for.
- Kilix 95 `44525e24` keeps the first-run voice install off the desktop. Its
  package build output was painted over the first desktop page of a new
  login, and the install could read keys typed at the desktop. It now runs
  with stdin closed, in its own session without the desktop's terminal and
  with git's terminal prompt off, and writes its output to `default-voice.log`
  in the desktop's private state.
- Release acceptance clean-builds the pinned catalog one entry at a time:
  each entry is built, verified and deleted before the next. It kept every
  build until the end, and on the default 20 GB acceptance disk it ran out of
  space. Each entry, failed or not, prints the guest's free space just before
  its build is deleted; a passing check records those lines in the
  acceptance report.
- Complete an install made without a network mirror. A pkgsel pre-hook defers
  the preseed package list to first-boot provisioning when the target has no
  network package source; wired interfaces then get DHCP from the base
  system's dhcpcd until provisioning hands them to NetworkManager; and
  `apt-setup/disable-cdrom-entries` disables the install medium's apt entry,
  which provisioning's apt provenance check refused. Network installs keep
  the same package selection.
- Install Kilix Playalong's default models when they are missing, by the
  owner's 2026-11-08 decision: Demucs htdemucs_6s, Basic Pitch and Whisper
  medium.en, under the standard distribution policy. Demucs ships in the image
  as `demucs-htdemucs-6s.tar`, which holds Meta's unchanged weights file and
  the Demucs MIT text. The build writes it from Meta's pinned URL and checks it
  against `provision/demucs-model.json`. A fresh install takes Demucs and
  Basic Pitch from the image. An online upgrade downloads Whisper medium.en,
  and also Demucs when the image did not supply it. A failed download installs
  nothing and the next upgrade retries; the receipt it leaves without files
  reads as "not installed". The model wizard's Playalong page answered no, a
  licence of one of the three refused in the model wizard, or
  `KILIX_PLAYALONG_MODELS=0` in the shared settings file declines all three;
  refusing only Whisper large-v3's licence declines nothing, and an answer that
  cannot be read installs none of them.
  Whisper large-v3 gets its own licence record, `faster-whisper-large-v3`
  (owner determination 2026-11-08). It is offered for lyrics that are not in
  English and is never a default. The carrier gives whisper-medium-en the
  delivery mode `playalong-default-upstream-download`, bound to
  `provision/playalong-models.json`, and carries the owner's distribution
  record. Kilix is `beb39587`, kilix-content is `c8f0b0f5` (it selects
  Playalong `a11a0219`), and kilix-license is `f8486ed3`. This round also folds
  in the round-3 wording fixes.
- Offer Whisper medium English (`whisper-medium-en`) as a second Whisper
  dictation model, a first-use download with its own licence record (owner
  determination 2026-11-07), and carry it in the model-compliance carrier.
  Add `kilix transcribe` and `kilix split`; split's Demucs htdemucs_6s weights
  come only through their own licence record, `demucs-htdemucs-6s` (owner
  determination 2026-11-08), and run offline. Fix the three known issues of
  the LFM2 notice round: Needle `a887e2fa` no longer calls an uncovered notice
  licence "not accepted", Kilix's voice installer defaults to the release's
  kilix-voice `1a4e63b`, and the release-dictation fixture supplies
  `KILIX_SECRETS_REF`. Kilix is `44b992ae`, kilix-content is `de2764f8` and
  kilix-license is `80aab439`.
- Deliver LFM2's terms as a notice, by the owner's 2026-11-07 determination.
  Image installs and upgrades record a notice receipt that claims no
  agreement, and never answer terms that need a typed agreement. The terms,
  including the commercial-use limitation, are shipped and not waived. Kilix
  is `b0c8939b` and kilix-content is `d57fa62f`, which selects Needle
  `5cbff317`; Needle's own bundled kilix-content carries the same notice
  record and delivery. kilix-license is `0984dd22`. Needle reads an unquoted
  spaced path only when that exact path exists and a bare right, left or down
  before an explicit path as the placement; its grammar alone reads 1352/1383
  development cases with no wrong action, against 1346/1383 before. Admitted
  results with the model were not rerun.
- Select Ask weight `lfm2-kilix-v5e1-wse-20261106.9` as the default command
  model. Delivery `lfm2-kilix-commands-20261106-v9` replaces
  `lfm2-kilix-commands-20261106-v8`. Kilix is `0ee27c65` and kilix-content is
  `5a472380`. kilix-license is `65e5ae07`. The modified-model notice is
  `65e4cd26`. The archive is published as kilix-needle release
  `lfm2-kilix-commands-20261106-v9`. Seat review does not cover this weight.
  GPU development admitted is 1346/1383, probes 61/64, fresh confirmation
  146/160, operational 28/32, and expand 8/8. Admitted losses versus
  `20261106.8` are zero on those suites. CPU was not run.
- Select Ask weight `lfm2-kilix-v5e1-wse-20261106.8` as the default command
  model. Delivery `lfm2-kilix-commands-20261106-v8` replaces
  `lfm2-kilix-commands-20261106-v4`. Kilix is `5b2da2f8` and kilix-content is
  `51e87e76`. kilix-license is `be1bf18d`. The modified-model notice is
  `61784d40`. Seat review does not cover this weight. The archive URL is not
  uploaded yet. GPU development admitted is 1346/1383, probes 60/64, fresh
  confirmation 145/160, and operational 28/32. Admitted losses versus
  `20261106.4` are zero on those suites. CPU was not run.
- Select Ask weight `lfm2-kilix-v5e1-wse-20261106.4` as the default command
  model. Delivery `lfm2-kilix-commands-20261106-v4` replaces
  `lfm2-kilix-commands-20261104-v8`. Kilix is `dda0072b` and kilix-content is
  `9ddc492e`. kilix-license is `a516f392`. The modified-model notice is
  `a71fadf0`. Seat review does not cover this weight. The archive URL is not
  uploaded yet.
- Install python3-torch and the pinned model-converter dependency group on
  upgrades before running the required converter installers.
- Build RC1 from the patched 0.2.2.1 baseline and the selected 0.2.3
  desktop, terminal, camera, model integration and transport changes.
- Keep Waydroid optional. Installation and upgrades stage its first-use
  helper; launching Android installs the application on demand.
- Verify the default model archive against its exact catalog inventory and
  distinguish bundled speech models from downloads requested on first use.
- Retain the 0.2.2.1 password transcript protection, offline defaults,
  standard licence policy, conversion tools and updater fixes.
- Select the trained `kilix-qwen-sft1-2b` Help model. Explicit
  `kilix help-setup` prepares local answers with commands, short explanations
  and documentation links; `kilix help-search` works without model weights.
- Bind RC3 to the aligned diarization catalog. Kilix `e6c946a1` serves
  kilix-content `00fe843`, and the model-compliance receipt is `8e30956a`.
- Pin Kilix to `d7cf37e8`, whose content catalog `c9901809` records kilix-find.
  Model artifact records are unchanged. The carrier is `c578757b` and its
  receipt is `c233c030`.
- Keep Ask `lfm2-kilix-v5e1-wse-20261104.8` and Help `kilix-qwen-sft1-2b`
  as the defaults included in the 0.2.3 RC4 candidate. The Help record pins
  source `4abc52e9236899a05738807d32a3431270b6a3c2`.
- Point Kilix at `e7296d14`. `kilix ask` is documented as the person-facing
  route. The content catalog pin is unchanged.
- Point Kilix at `7844cf3e`. `kilix llm lab` lists edit options and does not
  load a model. The content catalog pin is unchanged.
- Point Kilix at `8f99917a`. The installed GParted program starts through
  sudo, and Kilix asks for the password in a dialog. The content catalog
  pin is unchanged.
- Point Kilix at `55dd1651`. The catalog records playalong, Help source
  `4abc52e9`, and Needle source `073f5e03`, and a fresh setup installs
  Piper voice kilix-female-02 with no speech prompt. The content catalog
  pin is `bc7ab69d`. Model artifact records are unchanged. The carrier is
  `988b30d9` and its receipt is `27e7dbc6`. The attached seat records still
  describe the `c9901809` review.
- Point Kilix at `273347ac`. Catalogued Paradee 1.2 stays optional and is
  not an advertised model; its Apache-2.0 receipt names Sahil Mahendrakar.
  The content catalog pin is `020a186a` and kilix-license is `7de1b709`.
  Desktop first run installs Piper voice kilix-female-02, and the greeting
  session uses that voice. Kilix 95 is `ede37270` and kilix-voice is
  `1a4e63b1`. Advertised model artifact records are unchanged. The carrier
  is `8cda0b9c` and its receipt is `a706255e`. The attached seat records
  still describe the `c9901809` review.

## [0.2.2.1] — 2026-11-03

- Remove submitted Model Setup passwords from displayed and saved terminal output.
- Accept positive fourth-part maintenance versions in release selection, ordering, provisioning and media tooling.
- Preserve the 0.2.2 runtime closure and platform limitations.
- Install Needle and conversion software during OS installation and upgrades,
  without administrator password prompts inside Model Setup.
- Supply nine verified default model assets in the ISO and reuse the same
  checksummed bundle on upgrades, preserving model selections.
- Handle standard licences by local distribution policy, retain compatibility
  with existing receipt readers, and expose installed licence documents.
- Keep Whisper Tiny out of the defaults until a compatible GGML runtime ships.

## [0.2.2] — 2026-09-23

- Keep successful model setup categories complete when another model fails,
  and explain unavailable local LLM backends before preselecting a model.
- Start managed Qwen with all three selected models regardless of JSON key order.
- Carry completed speech fixes in 0.2.2; defer remaining F104 qualification to 0.2.3.
- Record the owner's F101 audio qualification deferral to 0.2.3, without
  regrading earlier evidence or claiming qualification in 0.2.2.
- Normalize installer and ISO file metadata so the builder's permission mask
  and user identity do not change the resulting image.
- Open pane logs faster with direct viewer startup and cached transcript replay.
- Honor explicit desktop provider selections when another provider is running.
- Keep long built-in Settings panels scrollable above Apply and Cancel, with
  every Voice control reachable and a default dialog that fits 640x480.
- Lay session panes in rows of at most four columns. One to four panes are
  one row. The fifth pane starts a second row and the ninth a third, so
  twelve panes stay four by three.
- Install Kilix Female-02 epoch 80 by default from the model wizard. The
  weights are the kilix-voice release `kilix-female-02-epoch80`. Kristin
  stays available when Female-02 is not chosen.
- The selected host includes the fingerprint reader and the focus-order
  kitty-input pins. The Qwen content authority matches catalog
  `8085aed526aa9b129cf0c032658797b21d7fe6c7`, and the carrier follows that
  gitlink. Advertised speech records stay unchanged.
- Select kilix-female-02 checkpoint 80 as the system voice. Piper uses it
  when no explicit voice is saved. An explicit Kristin model stays Kristin.
- Give Avatar a saved 0–100% conversation volume. Owned speech applies that
  gain to the active turn. System announcements and intro/outro songs stay
  capped at 20%, and the master mixer is unchanged.
- Select the host commit that accepts Codex max reasoning effort and the Amp
  catalog pin for the nonblocking control probe. Speech-model records stay
  the same, and the carrier follows that host's content gitlink.
- Ship the approved Ollama 0.32.14 CPU + Vulkan runtime as a pinned offline ISO
  carrier. Provisioning safely extracts its closure and notices, then enables
  a hardened system service at `127.0.0.1:11434` and an `ollama` client on
  `PATH`; no model weights are carried or fetched during provisioning.
- Publish an OS-owned, pinned `RELEASE-DISPOSITION` beside the Ollama carrier's
  `BUILD-CLOSURE`, recording owner-approved shipping and partial reproducibility.
- Put `libvulkan1` and `mesa-vulkan-drivers` in the base package set for Ollama.
  Nouveau firmware remains opt-in, and ggml's default Vulkan device selection
  skips CPU Vulkan devices so machines without a GPU use Ollama's CPU backend.
- Advance the selected Kilix host to include native Windows CPU/RAM counters
  and an isolated packaged-counter check. Linux discards a CPU interval when
  logical CPU count changes; physical Windows GUI rendering remains under review.
- Run a Kilix Ask request that starts with a `panes:`, `apps:`, `agents:`,
  `files:` or `system:` label as that job. Before, such a request kept its
  label and was refused. A `tmux:`, `logs:`, `pty:` or `desktop:` label is not
  taken.
- Read "worker" as an agent noun, a leading "one", and a stated model as
  "model X", "model=X" or "--model X" in Kilix Ask's launch grammar, and refuse
  a request that states one model for several launches.
- Revise the agent guide `docs/AGENTS.md` from the 0.2.2 route-discovery
  benchmark.

- Offer public, pinned Claudex through `kilix install kilix-claudex`, with
  verified catalog dispatch and team-plan/launch help in the host.
- Select rollout-log lookup consistently in the host, catalog and desktop SDK,
  and answer named-city weather requests through Ask Kilix.

- Offer the optional firekitten paperclip desktop from startup setup while
  retaining the regular Plebian-OS wallpaper by default. Load scenes and the
  distant optimizer pause when unfocused and can be configured or disabled.
- Add status-widget context settings, saved-ZIP weather and a lone-Super Start
  gesture on the supported Linux desktop, with matching Settings/SDK controls.
- Limit system announcements and startup/shutdown songs to 20% output, with
  a separate quieter announcement setting and unchanged master volume.

- Offer missing diarization and Pocket TTS conversion software during Model
  Setup after licence consent and before model downloads. Keep choices pending
  when optional software setup is declined or fails, so setup can be retried.

- Expose an installed claudex client through `kilix claudex route` and
  `kilix claudex usage`, preserving arguments and exit status. Include matching
  workflow guidance and help for the optional client.

- Share Amp and Music playback through one session using kilix-mpv for general
  media and MIDI. Preserve native EnCodec file/live playback, protect indexed
  queue changes, and verify the packaged spectrum filter during installation.

- Recognize fresh-session requests, explicit exact-message payloads and desired
  application openings in the shared Ask grammar. Preserve literal arguments
  and complete-request validation for all three backend choices.

- Include live pane/tab inventory routing, receipt-bound completion of staged
  agent messages, and exact reasoning-effort settings for Codex launches.
- Reuse unchanged interactive model licence acceptances on retry, and resolve
  catalog-pinned model converters for installations outside the OS image.

- Include AccountsService for LightDM user discovery. Deliver the optional
  NVIDIA driver helper through both ISO installation and transactional updates,
  without automatically installing a proprietary driver.

- Include classifier-routed `kilix ask` and `kilix ask --voice`, the Ask Kilix
  desktop entry points, and the matching Needle catalog selection. Preserve
  desktop actions, managed sessions, native Windows support and reviewed voice
  cleanup fixes in the same release. Verify routing in the selected source pins.

- Add managed coding sessions with exact launch settings, explicit folder trust,
  focus-preserving panes, private run logs and cancellation. Fresh installs and
  updates deliver `kilix-session` alongside the `kilix session` host verb.

- Install the pinned EnCodec 24 kHz and 48 kHz converter software on fresh installs and
  updates, with root-owned runtime support and unchanged model licence gates.
- Select the Downloads initialization and remote-print parser repairs for 0.2.2.
- Keep the optional diarization converter opt-in during provisioning.

- Select kilix-mpv `.4` and the matching terminal launcher after frozen RC6:
  pixel controls, fullscreen, verified local shared-memory transport, persistent
  diagnostics and terminal recovery. Fresh installation and updates verify the
  package and restore the prior player on failure; system mpv remains available.

- Add optional checksum-verified offline Voicebox installation and transactional
  update rollback without replacing user data or acquiring models.

- RC6 disables automatic idle locking by default and leaves lid-close behavior
  to the desktop session's power policy. Fresh installs and updates install the
  same logind defaults. Updates preserve explicit operator settings and leave
  unfamiliar session configuration unchanged, with a diagnostic. Rollback
  includes the lid configuration and screensaver integration files.

- The lifecycle successor binds Pleb's session children and Kilix's transcript
  and native-window observers to their actual parent processes. Kilix selects
  telemetry `ca58e4a`; automatic samplers exit after their last registered
  process consumer, while explicitly persistent service behavior remains.

- RC4 selects workflow model readiness and licensed setup, optional desktop
  enablement, verified YOLOX runtime selection and native-package v2 remote
  build compatibility (Needle `12f5f7b`, content `2eb9121`, Kilix `1c8b5f8`,
  desktop `90d1a0f`). Model mappings and bytes are unchanged.

- Standalone closure selection keeps the private session and closure files
  owned by the selecting user when its bounded transaction runs through sudo.
  Rollback preserves the original file ownership and permissions; image
  configuration and installed tools retain their existing modes.

- Earlier RC4 selects Needle `083f1fb` (content `191abbc`, Kilix `296a8f8`,
  desktop `cea38b7`). Adds compact read-only agent startup context, the Kilix
  Workflows guide and a bounded request-local parser cache that preserves
  grammar, input limits and refusal rules.

- RC4 selects Needle `deb1225` (content `2f5f3d7`, Kilix `e97e52a`, desktop `fdc50f8`): deterministic request handling, explicit-socket tmux, structured actions and receipts, and measured action guidance. The host includes the embedded-app keyboard fix that keeps press/release identity stable when Shift is released first and prevents duplicate modifier ownership. Engine `84e9f1d` remains unchanged, with supported-Debian build evidence and explicit non-green hosted CI limitations.

- kilix-needle `747ae37` and kilix-rtsp `74a8eb6` (kilix-content `716a672`, Kilix `7aaf724`, Kilix 95 `d0732cf`): journal round 4 lifts held-out journal first requests from 58% to 80.6% (12/12 end to end), and a camera view left detached for 30 s exits, so re-attached copies cannot pile up (one camera desk had 29 copies of a single stream). The voice compliance carrier is regenerated against the new content gitlink and regraded.
- kilix-needle `03c3462` (kilix-content `5b1a446`, Kilix `0b34f93`, Kilix 95 `35a8908`): each job loads its engine only when a request needs it (in a mixed-load A/B the Needle CLI went from 46% to 83% success on pane tasks and MCP from 70% to 92%), with exact pane typing, and setup gives Codex's MCP entry 180 s tool and 30 s startup timeouts. Kilix's agent guide gains the per-task table from the RC3 full benchmark.
- Whisper dictation works as set up on an installed machine (Kilix `0b34f93`, engine `84e9f1d`): `kilix stt --setup-default` now gets the pinned model sizer (`b58b871`), so it offers Whisper small.en on capable hardware instead of always the compact Vosk model, and Kilix's settings and the dictation and read-aloud chrome know `whisper` and `piper`, so `kilix voice status`, `doctor` and the buttons report and check the real defaults (Whisper, Kristin) instead of vosk and espeak. kilix-content `5b1a446` re-pins kilix-needle `03c3462`; the voice compliance carrier is regenerated against it and regraded.
- Token-cost round 2 (Kilix `f5c66d3`, Kilix 95 `0acdb4a`, kilix-content `19fa9f9`): Kilix's pane verbs now say what they did and refuse a missing or shared title in one line; `kilix --help` and `kilix pane --help` lead with the common tasks as complete commands, and the agent guide says no pane list or subcommand help is needed first. `kilix games play` run from an agent's shell sets the game up and opens it in a new tab instead of failing for want of a Kitty terminal. kilix-needle `67b97ac`: agent launches read "no task" by structure, a request naming a job runs as that job, journal, package and service questions are read by their parts, and a game already in the content store counts as ready. The voice compliance carrier is regenerated against the new content gitlink and regraded.
- Whisper small.en dictation (owner, 2026-09-29): the model sizer names `whisper-small-en` the default dictation model on x86-64 machines with AVX2, 8 logical CPUs and 16 GiB (`small-en-us` elsewhere); Kilix 95 offers `kilix stt --setup-default` at every start until the user answers yes or no; kilix-voice runs it through the pinned kilix-whisper-stt provider (faster-whisper, int8 CPU), which drops segments Whisper rates as probably not speech so a microphone pop types nothing. The weights are the licence-gated faster-whisper-small-en asset (MIT; OpenAI and SYSTRAN), downloaded on first use. The compliance carrier covers it, and its content interface is now bound to Kilix's own content gitlink.
- kilix-needle `2a5b856` and kilix-tui-utils `d910110` (kilix-content `6b29514`, Kilix `f3fdbac`, Kilix 95 `8691f54`): exact pane commands in agents' wordings skip the model, an agents launch sent to the panes CLI runs as the agents job, a tool call may run to 768 tokens, the MCP logs provider and plan/act guidance are stated up front, and a bare `kilix panes` lists panes without a terminal.
- Pleb `7d4f2ca` sets the microphone input to 45% on a user's first session (once, so a level the user picks later is kept; `PLEB_MIC_DEFAULT=off` leaves it alone). The reference laptop's internal microphone opened at 25%, too quiet for dictation, and clipped at 60%.
- kilix-needle `9688501` (kilix-content `cd317fb`, Kilix `0375060`, Kilix 95 `08f8e02`): an agents request its grammar reads completely launches without the model, so a long directory is never rewritten, and the files job reads name searches in agents' words and answers help with the accepted forms.
- Ctrl+Shift+D dictation no longer ends empty: the microphone's start-up pop read as a finished utterance, so every turn closed in about three seconds. kilix-voice `ce56c4a` (Kilix `5288014`, Kilix 95 `21abf9e`) keeps a Vosk turn listening until a word is recognised.
- kilix-needle `79b9387` (kilix-content `b67efa8`, Kilix `94f58da`, Kilix 95 `a84d989`): a tab rename needs a rename in the clause that holds the name, typed commands reach plain `sh` panes, pane ids name panes, exact pane commands are read without a model and still checked, agent launches take an explicit directory, refusals carry a hint, the MCP server's descriptions and results are smaller, and its Codex entry forwards the whole Kilix environment.
- VibeVoice dictation runs: kilix-voice `00a6cff` runs vibevoice-asr-bitnet through VibeASR.cpp, which Kilix `848ceea` builds from a pinned commit (`kilix voice vibeasr`); engine `467c8aa` enables the dictation button once it is built. Ctrl+Shift+D toggles dictation (engine `5b5bb03`, Kilix `401e7aa`). VibeVoice consent binds the exact GGUF bytes the runtime loads (kilix-voice `1590757`), Bonsai drops `--no-verify` and pins every VibeVoice member (`7464828`), and the no-weights census and guest check now cover every carrier model and install route. The owner amended condition C2 of the VibeVoice ruling (installable and runnable in 0.2.2); the compliance carrier is regenerated and regraded.
- Install `strace` by default on both install paths (preseed and `install-deps.sh`), a system call tracer for finding why a program hangs or fails.
- Install `htop` by default on both install paths (preseed and `install-deps.sh`), an interactive process, CPU and memory viewer.
- Install `shellcheck` by default on both install paths (preseed and `install-deps.sh`), so shell scripts can be linted locally the same way CI lints them.

- kilix-needle `e962930` (kilix-content `9a4a84d`, Kilix `a9d6fee`, Kilix 95 `2721b07`) runs nothing for a pane request that is taken back ("never mind", "scratch that") or that reports a written or third party's instruction, reads "whichever tab …" as a description rather than a name, and starts `btop` for "with btop inside".
- Image Analyzer builds from a clean checkout again: kilix-object-detect `05623f3` (kilix-content `cf59880`, Kilix `2b11ac7`, Kilix 95 `b098b48`) stages its pinned kilix-motion-detect when no `F120_PREFIX` is given. `096dd5a` stopped every catalog and first-use build at "F120_PREFIX is required", which the RC2 VM acceptance catalog gate found.

- Harden Avatar-owned speech (kilix-voice `4260f77`, Avatar `9021e60`, Kilix `4717e15`): admission stays atomic without holding the voice daemon lock through engine preparation; turns report `superseded` and `expired`, carry the daemon instance, and show the daemon's reason in Avatar; `kilix-stt --recommend` and the settings **n** key return.
- Add the pinned Avatar conversation launcher, private Codex sign-in/key setup, persistent model defaults, and owned speech/dictation runtime.
- kilix-needle `be7928f` (kilix-content `c3bde22`, Kilix `2ad029a`, Kilix 95 `f9cfca9`) refuses pane requests that report someone else's instruction, keeps all its state in one directory under `~/.local/gpu_terminal/kilix-apps/kilix-needle` (moving the system normalizer profile and logs index from `~/.local/share/kilix-needle` on first use), searches `*.md` for "markdown files", and gates the system and files jobs on blind held-out sets.
- kilix-needle `67d17e2` (kilix-content `091982f`, Kilix `4f11836`, Kilix 95 `a8b2853`) adds read-only files and system jobs and exact apps controls for audio, music, voice and text size. It refuses pane requests that give a time or a condition, and adds maximize, rename-pane, swap and move-tab actions to the panes model's schema.

- Install `xdotool` by default on both install paths (preseed and `install-deps.sh`) for scripted X input and window control.

- The instrumented acceptance image keeps the release apt lifecycle. It clears release mode only to allow SSH and unattended install; `PLEBIAN_OS_LIVE_SECURITY_UPDATES=1` still moves the guest to live Debian security sources and enables security upgrades after firstboot, so the live-security-source and security-upgrade checks it always required can pass. Non-release images are unchanged unless they set it.

- Kilix 95 Document Reader opens TXT, Markdown and PDF files with passage progress and playback controls. Explicit Kristin opt-in installs the voice before changing the shared read-aloud default. Include poppler-utils for PDF extraction.

- kilix-needle `e66ec13` (kilix-content `e4acba8`, Kilix `e7edfce`, Kilix 95 `8d4bddc`): each request it answers is added to a private local history for improving its grammar and models. It is bounded, never delays or changes a request, keeps no pane names, runtime errors or command lines, and `KILIX_NEEDLE_HISTORY=0` turns it off.

- System voice announces stable power-source changes, low local disk space, and successful whole-stack updates that leave the session awaiting restart. Failed updates and automatic restarts do not emit a restart-required notice.

- Enabled system voice says Goodbye before normal machine shutdown, using cached Piper audio and a logind delay inhibitor. Desktop shutdown waits briefly for acknowledgement; desktop restarts and disabling voice stay silent.

- Enabled system voice speaks cached warnings for overheating above 101°C, low/critical battery, physical network link loss, and sustained heavy swapping. Warnings are incident-based with recovery and cooldowns; temperature display preferences are independent.

- kilix-needle `56813ce` (kilix-content `e1c16cd`, Kilix `316d49c`, Kilix 95 `e1de5b5`): the apps job loads no model. The request's own reading proposes every call it supports, and the same checks admit them, in the order the request asks. It scores 111/146 on held-out v4, against 93/146 for the tuned model, with no unsafe action, and answers in tens of milliseconds.
- Offer optional system voice on the first Kilix 95 launch. Enabling it installs Piper Kristin, preloads it on subsequent desktop starts, and speaks a configurable startup greeting (default: hello). Settings can change the message, preload silently, or turn it off.

- Bashed Earth leaves through menus only (a pause menu and a match-over menu; Q no longer quits) and keeps a watched game playing between matches; Joustix starts the next game by itself when a computer rider loses (kilix-games `668faac`, kilix-content `14f9f61`, Kilix `f806654`, Kilix 95 `f34492d`; five rounds of independent review, the last SHIP).

- Complete lazy speech setup for Piper Kristin, Pocket Alba and all three catalogued Qwen TTS models, including interactive VoiceDesign.

- Restore 12-hour AM/PM time in the desktop taskbar, calendar popup, and Date/Time panel; align the built-in Settings clock default.

- Integrate the reviewed Needle app-request grammar and baseline log reader, and add `kilix help-search` for local documentation lookup. Keep existing model selections.
- kilix-needle `083b9ee` (kilix-content `5e1ed4e`, Kilix `abfc80f`, Kilix 95 `34d3dd0`): the apps job gates on a fresh blind held-out set of 146 requests, and its tuned model apps-qat-3 passed it at 93/146 against the base model's 75/146, with no unsafe action.

- Run GUI apps and browser links inside panes with a supervised private Openbox. Wait for Openbox startup before launching the app; keep dialogs at their own size and restore focus after closing them. Terminal desktop entries open shell panes. Escape cancels an X11 drag, and dropping immediately releases its preview and pointer grab.
- Bashed Earth gains a Neural opponent (kilix-games `53ccef8`, kilix-content `ea18a98`, Kilix `c1ce074`, Kilix 95 `67b2402`): a trained network picks weapon, angle and power without searching trajectories and won 1,873 of 2,000 held-out duels against the five classic personalities. Player 1 can be set to Neural to watch it play, and the game's tests no longer write the player's options file.

- Record the accepted voice-compliance carrier, receipt and licensing source pins in ISO build metadata. Preserve the portable carrier path and verify every release-manifest value against generated metadata.

- Pair Kilix 95 CI with the final RC2 clock/chrome host before test-image construction; all 72 provider test files pass.

- Default the clock to 12-hour time with AM/PM. Right-click opens clock-only settings for time format, date, seconds and calendar visibility; changes save and reload live.

- Move Layout selection and enable/disable controls into the three-dash Start menu, with a return-to-Start entry. Remove the standalone Layout badge from the bar.

- Re-provisioning and post-update apt reconciliation restore pins from the selected split closure. This enables the live Debian security-source transition after an upgrade; invalid selected configuration stops the operation.

- The whole-stack updater reads the selected `closure.env` before deriving defaults, including the first hop from a 0.2.1 installation. An unreadable selected closure is refused.

- Integrate reviewed chrome charging indication, per-tab Layout controls and pane IDs; coding-session agents and rollout readers; help documentation; catalog and provider fixes. Main and RC2 select the same source stack.
- kilix-needle's agents job (kilix-needle `40a189a8`, kilix-content `03e2f02`,
  Kilix `5b39b61`, Kilix 95 `2683d2a`, kilix-tui-utils `03ffa1f`):
  `kilix-needle agents "…"` and the MCP tools `kilix_agents_plan` /
  `kilix_agents_act` launch Claude Code, Codex, Grok or qwen-omp in a
  directory (with a task, a resume, a model or a side), wait for a session to
  finish or to ask, and message a session; the request is the consent. Folder
  trust and permissions follow Kilix's agent-control and its coding-yolo
  setting (reviews R13 and R14). The catalog now gives it `session-write`.

- Agent guidance recommends Needle's local panes job for routine pane management,
  with direct-command fallbacks and verified targets. Pair Kilix 95 checks with
  the final host.

- Pleb logs host native-window opens and focus changes, with available process
  arguments and parent chains, to private rotating JSON lines for routing fixes.
  Pleb `69e30a6`, Kilix `f52a319`.

- Pane chrome opens the complete retained pane log in a searchable new tab.
  Charging batteries remain visible below full charge, and clock widgets refresh
  the local timezone. Kilix `5acc512`, engine `8b3711ec6`, Kilix 95 `82f81f5`.

0.2.2 is a source integration candidate. Artifact acceptance and final human
review remain open; no release is tagged or published. F101 audio and remaining
F104 qualification target 0.2.3. This section must not be
used to revise 0.2.1 artifacts.

### Changed

- The rc2 host pin is kilix `9101c7181e65fa08494bd1c20be1b84f09aaeac4`: `d7bebdf` with the camera stack re-pinned (kilix-rtsp `dc83447`: the view keeps a rolling history behind the live picture with replay keys and a detector button; kilix-object-detect `096dd5a`; kilix-nvr `25497a6`). `d7bebdf` is `e2431d7` with kilix-needle `bfacf6e7`, which keeps one selected model per job (panes behaves as before). From `e2431d7`: Terminal sizes that do not fit a signed cell index are refused, the matrix screensaver keeps its previous grid when a resize does not fit, and agent installers run a downloaded bootstrap only after its sha256 matches the pin. Kilix 95 is `731480a`, paired with `9101c71`.
- Kilix 0.2.2 offers hardware-aware text-to-speech auditions. Piper Kristin
  medium is the laptop-sized neural tier: its provider runtime installs only
  when selected, and its model remains behind the pinned first-use licence
  prompt. A reply benchmark measures provider startup and warm responses.
  The shared model-sizer adds measured speech profiles. The 0.6B Qwen CPU tier
  installs a locked runtime only after a live memory-fit check and keeps model
  weights behind first-use acceptance. On eligible NVIDIA hardware, the GPU
  tier also lazily installs a separate locked CUDA/FlashAttention runtime after
  a fit check. The 0.6B Base GPU audition uses its own measured profile and a
  fixed synthetic reference, with separate first-use weights. Pocket/Alba is
  now a measured, selectable CPU audition with a locked lazy Python runtime
  and licence-gated first-use weights. Its separate native runner remains
  research-only after malformed near-silent output. None of these changes qualify the release
  image or make Qwen the default.
- A fresh install no longer comes up with a MIDI synthesiser daemon holding the
  default sound card, which is the same card dictation records from. On Debian
  the `fluidsynth` package ships a systemd *user* unit that is enabled for
  every login, and that unit cannot be kept off the image by editing a package
  list: `libfluidsynth-dev`, which Kilix Amp builds against and which is this
  image's only route to `libpipewire-0.3-dev`, carries a versioned hard
  `Depends: fluidsynth`. Provisioning therefore disables the *unit*, by a rule
  that names no package — any enabled user unit whose program links an audio
  client library, or that declares a dependency on the sound stack, is
  disabled unless it is the machine's own sound server — and the VM acceptance
  run asks the installed system the same question. `plebian-os-update` now asks
  it too, after everything an update installs, so a package first installed
  during an update cannot quietly take the card back. With OS-layer self-update
  disabled (`PLEBIAN_OS_SELF_UPDATE=0`) the update can only use the provisioner
  the machine already has, and one from before this release has no hold-off:
  the update then warns that it did not re-check the card, and carries on. The
  check reads the `.wants/`, `.requires/` and `.upholds/` links that
  `WantedBy=`, `RequiredBy=` and `UpheldBy=` create, in every root-owned
  directory of the user-unit search path, by the link's name as systemd does;
  and it follows what the login target and every enabled unit pull in through
  their unit files and drop-ins — so a drop-in on `default.target` or
  `basic.target`, a type-level `target.d/` drop-in, an override or alias of
  `default.target`, and an enabled helper unit that `Wants=` the daemon are
  caught. It is not complete, and does not claim to be: it does not see a
  daemon started through a wrapper such as `sh -c`, per-account or
  `/etc/skel` units, generators (XDG autostart among them), or what the
  desktop session rather than the login target starts; the provisioner's own
  header lists every known gap. Where the remedy is a mask, it is never
  written over a file already in its place — an administrator's own unit in
  `/etc/systemd/user` is left byte for byte, and provisioning stops and says
  so instead. Ordering alone no longer condemns a unit: `After=` says when a
  unit may start, never that it opens anything, so a helper that merely runs
  after audio is up is left alone. An enablement nobody's package created —
  someone's deliberate machine-wide choice — is still removed, because the
  image's own acceptance fails while the card is held, but it is announced and
  recorded in `/var/lib/plebian-os/audio-holdoff.log` rather than undone in
  silence; a per-account `systemctl --user enable` is never touched at all.
  Both fresh-install package lists now name `libfluidsynth3`, the runtime
  library Amp actually loads, rather than the player: Amp links libfluidsynth
  in-process and renders MIDI through the General MIDI SoundFont, which is
  kept. Scoped to Debian, the release distribution; other distributions
  package the player differently.
- The image ships `feh` as the still-image viewer, on both the Debian-installer
  path and `install-deps.sh`. Evince remains the PDF handler and mpv the video
  player; without `feh` a PNG or JPEG from a file manager had no dedicated
  viewer on a fresh install.
- Kilix Start and status widgets open anchored drop-downs above the panes.
  Panes keep their size and live contents; popups fit the window, restore
  focus and consume outside clicks used to dismiss them. The release selects
  rc1 host `363d0222` (over `3a257725`) merged with the lazy-TTS follow-ups
  through `29fbaa5` (merge `252aad6`) and Kilix main, head `7c37f93`, with
  engine `054ec5b` (rc1's `8f423846` plus the echo, Wayland scale and pane
  memory fix) and desktop `c642ef3`. rc2 then merges kilix-needle (host
  `2ba9baa`, desktop `43870de`; then `2bb9609` / `7eac552`, which keep a live
  pane's transcript when the broker's `list` misses it, then `dc6171a` /
  `5fe9e45`, `806ea6c` / `d69096c`, `338e593` / `f170c44`, whose
  kilix-needle binds a program to the clause that asks for it, and
  `4802125` / `dda40f6`, which add `kilix install yolox`, and `d7bebdf` /
  `93bd0cc`, whose kilix-needle keeps a selected model per job, and `9101c71` /
  `731480a`, which re-pin the camera stack): drive Kilix panes and tabs from plain
  requests with Cactus Compute's Needle 2, installed from the catalog, whose
  engine, runtime and base checkpoint download only after the first-use
  licence is accepted.
  The host pins the rc1 content catalog and includes floating chrome, model
  setup, native build support, supplied-model installation, private catalog
  build caches and hardened fetched-source permissions. The other release and
  feature qualification gates remain open.
- The closure selector can explicitly select one full development source commit
  with `--development-commit` for an untagged diagnostic transaction. Origin,
  complete manifest, component ancestry, exact target-tool and atomic rollback
  checks still apply; recovery metadata distinguishes this from release
  acceptance. Normal release selection continues to use tags.
- The Kilix content catalog offers Kilix Techno (F124) and Kilix Graphs:
  catalog admission at `3891c234` and the contained-app fixes from `79519e95`
  are retained in the current host selection. `KILIX95_REF` pairs its CI with
  the same Kilix commit. Each application entered behind independent review
  (`releases/0.2.2-notes.md`).
- A whole-stack update refuses to start when sudo needs a password and no
  terminal can answer it, rather than failing mid-transaction and leaving the
  closure selected but not installed.
- A failed update records `failure-reason` beside its retained recovery state:
  exit status, the command that tripped the trap, whether the rollback
  completed, and the commands that restore coherence.
- An incomplete rollback names `plebian-os-select-closure --rollback` instead of
  printing retained paths and stopping.
- The artifact's build-info records `PLEBIAN_OS_NETINST_MAX_BYTES`, without
  which `build/acceptance-release-iso.sh` fails its first manifest check — true
  of every release ISO since 0.2.0.
- `KILIX_DESKTOP_SDK_REF` advances to `401b8ef9`, one commit past the graded
  `3da47dec`, which both independent seats state their reviews cover, and in
  rc2 to `b4dc784d`, whose layout check passes on the SDK's own tree.
- `KILIX_MEDIA_SDK_REF` advances to `7b9170ec`: the vendored ggwave digest is
  now recomputed by the build instead of declared and never checked.
- VM acceptance waits for the sum of a check's own guest time limits. The
  voice check chains a 180-second recognition smoke after several 15-second
  probes and was cut off at 15 seconds on a busy host (0.1.9 fixed it with a
  flat 195 seconds, which never reached this line and no longer suffices).
- `KILIX_ICEWM_REF` advances to `ea45b9ab`, the revision the desktop SDK is
  conformance-bound against; the 0.2.1 pin was seven commits behind it and
  lacked the bridge module the SDK imports.
- `KILIX_VOICE_REF` advances through `06d1f672` (a selected-model test fix) to
  `c67c5337`, adding interactive TTS tiers, first-use Piper/Qwen/Pocket
  selection, GPU fit visibility and the guarded 0.6B Base audition.
- The speech-recognition model is no longer downloaded by the image. Through
  0.2.1 firstboot fetched the Vosk `small-en-us` acoustic model and required it
  installed before provisioning finished, with no licence shown and no
  acceptance asked for. The image now ships no model bytes and performs no
  unattended model download: read-aloud still works out of the box, and the
  dictation model is to be acquired the first time it is wanted, through
  kilix-content's first-use flow, which shows the model, its upstream source,
  its size, its licence and its licensor and records an acceptance receipt
  **before** anything is fetched. `PLEBIAN_OS_INSTALL_VOICE_MODEL` keeps its
  name and changes meaning, to "this release advertises a first-use pull"; its
  pins stay, as the identity that later download is verified against. The Vosk
  library is code, not weights, and stays pinned for the same reason. Owner
  decision OD-BB, under OD-S.
  The rc1 closure now carries the first-use flow and covering-receipt gate.
  Users must accept again through the licence screen because 0.2.1 receipts
  are not read. Amp's unavailable-model refusal is silent. A supplied
  `--from DIR` installation records acceptance, not the source or provenance
  of the files. The flow has not yet been exercised in a built guest: no VM or
  ISO has been built from rc1. See `releases/0.2.2-notes.md`, *Known
  limitations*.

- Keys in a `kilix run` pane no longer turn into Alt chords after leaving the
  pane with an Alt binding: modifiers are injected with the key that needs
  them and released with it, and the pane releases everything on focus-out.
- `KILIX_RUN_BROWSER_PROFILE` gives contained browsers -- including the
  desktop's Web Browser menu, which opens in a `kilix run` tab -- one
  persistent profile instead of a disposable one per launch, so logins survive
  the pane. Unsafe shared or symlink ancestors are refused; an owned profile
  below safe parents is made private without changing its parents.
- Copied text survives closing the app that copied it. X keeps no clipboard
  store and the desktop shipped no clipboard manager; the session now holds
  CLIPBOARD and PRIMARY through `autocutsel` (`PLEB_CLIPBOARD` opts out).
- Classify `PLEBIAN_OS_DESKTOP` and `PLEBIAN_OS_KIOSK` as fresh-image
  defaults and installed operator policy. Release selection now validates and
  reports their manifest values without moving them into `closure.env` or
  overriding `/etc/default/plebian-os`.
- F107-A merged: split release closures (release-controlled keys may live in
  `/etc/pleb/closure.env`), the release-hop acceptance harness, and the
  fail-closed F100 voice-carrier guard. The guard now opens only for the
  release's verified model compliance carrier,
  `releases/0.2.2-model-compliance/`, which binds each advertised speech model
  to its pinned asset record, licence record and texts, and owner determination,
  under a receipt graded by two independent seats (`KILIX_LICENSE_REF` is newly
  pinned for it).
- Updating a host whose Go is below 1.26, Debian 13's 1.24 included, no longer
  fails with "Go toolchain is still below 1.26 after install": the updater's
  `umask 077` had left `/usr/local/go` readable only by root.
- A failed update now rolls Kilix back completely. Pleb sets
  `submodule.recurse` on Kilix, and a recursive checkout could die part-way
  (an engine submodule with linked worktrees), leaving the checkout on the new
  commit with half its files reverted and no reason given.
- The updater refuses, before it changes anything that matters, when the
  per-user Pleb `session.env` points the desktop at another source tree or
  engine, and when an apt source outside the Debian archive would fail the
  release provenance check at the end of the update. Both refusals name the
  file to change and how.
- A developer layout's command links no longer stop an update: links that
  already reach the right file are rewritten in place, and tmux-tui and `tb`
  links into another source home's managed checkout are taken over.
- The desktop declares its portal backends in
  `/etc/xdg-desktop-portal/pleb-portals.conf` instead of leaving every
  interface to a last-resort fallback. ScreenCast and Screenshot are stated as
  not provided: the audio server is PulseAudio and no PipeWire daemon runs.
- Modified mouse clicks and drags retain Ctrl, Shift and Alt in contained apps;
  releasing the gesture or losing focus releases their modifier ownership.
- `kilix voice doctor` diagnoses input and output independently, identifying
  null output, missing input and monitor capture from the selected routes.
- Throwaway browser profiles are reaped as soon as their owning process is
  gone, not a week later; ten dead ones made 1.2 GB on one 0.2.1 machine.
  A live owner's profile survives regardless of age, including legacy names
  and cases where the process start time cannot be read.
- A pane may send text to another pane in the same window; broadcast, windowless
  and cross-window sends stay refused.
- Kilix 95 Settings surfaces `KILIX_CHROME_TAB_BAR_EDGE`, a shared setting it
  had never exposed — a gap that shipped in 0.2.1 because CI tested against a
  Kilix predating the setting.
- Plain `plebian-os-update` advances to the newest published stable release
  before refreshing the stack. It bootstraps the target tag's own closure
  selector and updater, fails instead of silently remaining behind, and keeps
  exact-current revalidation behind an explicit `--revalidate-current` flag.
- The target updater is relaunched with the previous session's
  release-controlled environment values cleared, so an update started inside an
  older Kilix pane cannot override the newly selected closure with stale
  component refs.

### Added

- Joustix's neural rider (kilix-games `573162b`, kilix-content `f8e90ae`, Kilix
  `628a215`, Kilix 95 `2979ead`): a trained rider clears 89.3% of held-out
  waves against the autopilot's 1.0%; you can watch it or press N to take
  over, and the menus leave through QUIT (review J1). Kilix now also carries
  the pane and tab verbs (`kilix pane`, `kilix tab`, over `kilix_sdk.panes`)
  and requires known pane dimensions, rolling back incomplete quads.
- kilix-needle's apps job (kilix-content `b2743b4`, Kilix `394b6eb`, Kilix 95
  `440ecc0`): `kilix-needle apps "…"` and the MCP tools `kilix_apps_plan` /
  `kilix_apps_act` open Kilix apps and games in a new tab and show or hide
  top-bar indicators, pane buttons and pane CPU/memory readouts, make games
  available or not, or open a settings section. Every launch and setting
  change asks first; a yes given in advance covers only a plainly worded
  request, and a launch that may install always waits for a person (review
  R12, eleven rounds). Panes behaves as before.
- The kilix-games catalog entries move to `3f81a74` (kilix-content `b8e4eee`,
  Kilix `14da49e`, Kilix 95 `b993e97`): trained neural players for Kilix Lander
  (98.4% of held-out levels landed against the autopilot's 55.0%), Kilix
  Brokeout (14.9% of held-out levels cleared in three minutes against 0.4%),
  Solitaire TUI (hint and auto-play) and a new Tic-Tac-Toe with an opponent
  proven to play perfectly; Kilix Pong's match options; every changed game
  leaves through its menus and restores the terminal on any fatal signal.
- `build/remaster-iso.sh` refuses media whose closure submodule gitlinks do not
  resolve on their remotes, not merely whose refs do.
- `--vulkan` remains compatible with the base Mesa runtime;
  `--vulkan-nouveau` adds only Nouveau firmware, and `vulkaninfo` remains
  qualification-only.
- A source-only Pocket TTS converter installer with immutable source and output
  pins. No model or converted weight bytes are carried.
- A local-build installer for the persistent Kilix Vulkan TTS worker. It
  verifies the immutable llama.cpp archive, the worker source, the Debian build
  inputs and a byte-reproducible 66,532,472-byte runtime closure before atomic
  publication, then discards its temporary source and build tree.
- A separate `kilix-ollama` app remains disabled by default. Its TCP mode keeps
  network-namespace isolation to avoid the system service's loopback port.
- A 0.2.1 in-place update does not yet acquire the offline Ollama carrier; the
  updater needs a bounded, integrity-checked release-asset delivery path.
- Enable `unattended-upgrades` for Debian security updates only, with no
  automatic reboot, and hold daily apt jobs until first boot finishes.
- Check release apt provenance in two phases shared by the provisioner and the
  updater: the install closure must come from the exact snapshot, and later
  indexes only from the official Debian archive for the installed codename.
- Refuse `--rollback` to a release older than 0.2.2 once a machine has left the
  Debian install snapshot.

### Fixed

- Install and keep the native EnCodec package on a machine that takes Debian
  security updates. rc1's package pinned libc6, libssl3t64 and onnxruntime
  exactly and byte-pinned every loaded system library, so dpkg refused it once
  libc6 or OpenSSL was patched, and it would have held those security updates
  back. The rc2 package states minimums, and the updater verifies each loaded
  library against its owning package's own dpkg checksums at or above the
  version built against. A package from rc1 is still verified exactly.
- Deliver Debian security updates to installed release machines. The
  `snapshot.debian.org` timestamp still resolves the Debian Installer and
  first-boot closure, but once that run commits apt tracks live `trixie`,
  `trixie-updates`, and `trixie-security`; previously every suite, security
  included, stayed frozen at the install timestamp for the life of the machine.
- Stop disabling apt replay protection globally. Snapshot sources carry
  `Check-Valid-Until: no` per source; the installer's and provisioner's global
  `Acquire::Check-Valid-Until "false"` is removed, and live sources are never
  activated while a global `Acquire::Check-Valid-Until` or
  `Acquire::Check-Date` override remains, or while an operator source for the
  live Debian suites turns off signature or replay checks.
- Move installed 0.2.1 machines to live Debian after their first committed
  0.2.2 update, keep hand-restored live sources instead of re-pinning them, and
  retire the installer's snapshot `sources.list` rather than restoring it.
- Accept newer Debian builds of the release's `bubblewrap` and `libseccomp2`
  versions as floors in `install-deps`, which also waits for the dpkg lock
  instead of failing when a background upgrade holds it. The Waydroid first-use
  helper does the same for `weston` on fresh 0.2.2 installs and reprovisioned
  machines; machines upgraded from 0.2.1 keep the previous helper until they
  are reprovisioned.
- Refuse amd64-only release inputs on other architectures before anything is
  downloaded: an enabled Waydroid closure, the x86_64 Vosk wheel when
  dictation is on, and the provisioner's fallback amd64 kitty bundle checksum.
  The provisioner and the updater name the per-architecture override instead
  of failing later inside `pleb install` with a checksum or ELF mismatch.


## [0.2.1] — 2026-09-01

0.2.1 is not integrated, qualified, tagged, or published. This section records
source work present on the development line; it does not create a release
closure and must not be used to revise 0.2.0 artifacts.

### Added

- Make normal installation media identity-free: Debian Installer now asks for
  hostname, full name, account name, and a concealed twice-entered password.
  Automated VM/CI media is an explicitly separate profile with protected hash
  or generated one-time credential inputs and no plaintext CLI password.
- Record the Debian Installer-created account and resolve provisioning from
  that root-owned record, with a unique uid-1000 account accepted only as the
  legacy fallback. Account names use Debian's restrictive policy everywhere
  they reach autologin, AccountsService, paths, or sudoers.
- Declare matching fresh-install and standalone-provisioning prerequisites for
  common compression formats, read-only hardware discovery, storage and bus
  inspection, thermal sensors, and `linux-perf` qualification.
- Test that the compression, hardware-discovery, and performance package sets
  remain present on both installation paths.
- Align both base-package authorities with the browser decision: Chromium is
  universal, Firefox ESR is left for the setup selection transaction, and
  `xfce4-screenshooter` is explicit for the desktop's Print shortcuts.
- Carry the system-monitor, desktop-SDK, IceWM, media-SDK, and Waydroid release
  roots through closure selection, first boot, reprovisioning, updates, build
  provenance, and acceptance. Each 0.2.1 tuple requires a canonical repository,
  an exact commit, and an empty branch, and the uv installer byte bound now
  moves with the rest of the release closure.
- Require the existing hash-bound Waydroid first-use helper in the 0.2.1
  release closure so a valid image cannot silently omit the accepted app's
  privileged setup path.
- Freeze the immutable Debian 13.5.0 amd64 bootstrap URL, checksum, byte
  ceiling, and the signed `20260727T000000Z` package snapshot after the
  latest-stable recheck confirmed that Debian 13.6.0 still had no archive URL.

### Required before release

- Put every repository behind an isolated top-level test runner with private
  filesystem and runtime roots, an allowlisted environment, bounded external
  resources, leak detection, and equivalent clean-console/live-Kilix results.
- Complete and qualify the interactive installer, Debian/Kilix engine refresh,
  system-monitor and model-sizing contracts, and shared lazy-install behavior
  before freezing the independent 0.2.1 closure.

### Fixed

- Contain the 0.2.0 starter credential during upgrade without changing local
  identity or password state. If the historical hash remains, password-based
  SSH is disabled for that account only through a validated transactional
  drop-in; already-hardened accounts and nonmatching SSH policy are untouched.

## [0.2.0] — 2026-08-19

Selected for the coordinated 0.2.0 candidate. The exact component and external
closure is finalized in `releases/0.2.0.env` for qualification.

### Added

- Stage a root-owned, hash-pinned Waydroid first-use closure without putting
  Weston, Android packages, or the roughly 1 GB image set in the base install.
  The first Kilix Waydroid launch requests this one OS-owned helper through the
  shared Kilix SDK, and Weston 14.0.2-1 is installed in the same serialized
  transaction as the exact Android runtime and images.
- Bound release downloads by connection time, total time and byte ceilings,
  clean up oversized partial output, and enumerate executable curl callsites so
  a future unbounded download cannot bypass the focused regression gate.

## [0.1.9] — 2026-08-14

Prepared 2026-08-12 and
[published 2026-08-14](https://github.com/itsmygithubacct/plebian-os/releases/tag/v0.1.9).
Supported upgrade source: **0.1.8**, the immediately previous coordinated
release. No direct skip from an earlier release is supported. The final
four-component closure, strict ISO and fresh-install acceptance, BIOS/UEFI
installs, and six-gate preserving upgrade are recorded in
[`releases/0.1.9-notes.md`](releases/0.1.9-notes.md) and the release's attached
provenance record.

- Brand every BIOS installer-menu level with the exact release version,
  including the top-level Advanced and accessible-dark menus and the nested
  dark Advanced menu. The remaster now fails closed if Debian's expected
  submenu-title set drifts, matching the strict-media operator gate.

### Added
- Make Kilix Voice's model registry a shared, versioned control-plane contract.
  `kilix-stt --models --json` reports the complete local catalog,
  installed/default state, runtime support, exact download sizes, and the
  common explicit install-and-default action without fetching anything.
  Provisioning and installed-VM acceptance reject a missing, malformed, or
  drifted `kilix.speech.models/v1` document.
- Evince as the image's dedicated PDF viewer. Fresh installs through either the
  Debian Installer preseed or the standalone provisioner now include the same
  native handler for PDF file associations, printing, forms, and annotations.
- Poppler GLib and GLib development files on both install paths, allowing
  `pleb install` to build Kilix's catalog-pinned terminal PDF viewer during
  provisioning. Poppler/Cairo remains its complete CPU raster path when GPU
  presentation is absent, with Evince retained as the application fallback.
- Require the exact checksum-verified `uv` 0.12.3 installer in the 0.1.9
  release manifest. Release loading rejects disabling or changing that policy,
  and provisioning verifies the installed binary before accepting the image.
  The enable flag, version, and installer checksum are now installed closure
  keys too, so an adjacent upgrade applies and records the same uv policy as a
  fresh image.
- Install `plebian-os-select-closure` on PATH for fresh systems, standalone
  provisioning, and transactional self-update. It is the twelfth hash-bound OS
  layer payload and participates in both the inner deployment rollback and the
  outer whole-stack rollback. Target selection also verifies and deploys the
  exact tagged selector and updater transactionally, bootstrapping new payloads
  and target update behavior when the starting release knows only its older
  transaction.
- Split release VM acceptance into two explicit lanes. The automated derivative
  now binds to a clean candidate commit, uses candidate-specific VM/artifact
  names, verifies exact build provenance plus failed/successful update paths,
  and emits a checksummed JSON result. A second wrapper validates the strict
  ISO's embedded closure and BIOS/UEFI boot entries before preparing exact-byte,
  operator-driven installs under both VirtualBox firmware modes.

### Fixed
- Keep LightDM ordered behind the complete bounded first-boot retry sequence.
  A one-hour provisioning timeout no longer releases the greeter between
  attempts, where it could cache Debian's fallback session before Pleb is
  installed; all three attempts now run inside one continuously activating
  service and the greeter appears only after success or final exhaustion. The
  transactional OS-layer updater validates and deploys that same runner-based
  lifecycle contract.
- Make the documented first 0.1.8-to-0.1.9 hop install the closure selector and
  target updater it needs. The two exact tagged tools and session closure now
  move as one recovery unit; an interrupted selection or explicit `--rollback`
  restores each tool's previous bytes or absence along with the previous
  session file.
- Reconcile the selected target's dependency policy during a whole-stack
  update, including Evince and checksum-verified system uv, then atomically
  rewrite `packages.list`, `versions.env`, and `apt-sources.list` only after the
  final checkouts, component versions, engine, and apt indexes validate. The
  outer transaction restores the previous provenance and uv binaries after any
  later failure.
- Install `libsqlite3-dev` through both image dependency paths so the
  catalog-pinned Kilix NVR can compile its SQLite-backed configuration and
  recording index on a fresh system. Release acceptance now proves this with a
  clean target-side build instead of inheriting a developer host's headers.
- Make automated release acceptance synchronize with the detached LightDM
  restart performed by `plebian-os-update --restart`. The gate records the
  prior service invocation, waits boundedly for a distinct active invocation,
  and fails immediately if LightDM enters the failed state, avoiding both a
  false failure during the restart gap and a false pass before it begins.
- Make whole-stack rollback cover Kilix's entire recursive submodule graph.
  Existing modules return to their recorded commits, target-only top-level and
  nested modules are deinitialized before their metadata disappears, and prior
  initialized, empty, and absent worktree states are restored. The target Pleb
  layer leaves recursive checkout enabled after its parent-first Kilix
  reconciliation so the installed 0.1.8 updater can coherently unwind the first
  hop to this release even though it cannot know every 0.1.9 submodule.
- Treat a closed terminal or SSH output pipe as an updater transaction failure.
  SIGPIPE is converted into a normal failing exit while the transaction is
  active, so the EXIT handler restores the OS/Pleb layer, checkout positions,
  engine generation, and install outputs instead of leaving a partial stack.
- Require every upgrade hop to execute the selector extracted from its target
  release tag. An installed older selector may not understand new manifest
  requirements; in particular, 0.1.8 predates 0.1.9's uv-pin and component-
  ancestry checks.
- Accept uv's current `uv VERSION (TARGET)` version output while still binding
  both installation and release provenance to the exact 0.1.9 semantic pin.
  The verified uv 0.12.3 binary now reaches `/usr/local/bin` instead of being
  rejected after its checksum-verified installer succeeds.
- Make firstboot and `sudo plebian-os-provision` transactional for the
  provisioner-owned OS/Pleb runtime and configuration files they replace. It
  snapshots branding,
  notices, helpers, Pleb launchers/session files, LightDM configuration,
  sudoers policy, and final provenance before its first such rewrite; an EXIT
  failure or signal restores the prior bytes, links, modes, and absences. An
  unsafe or incomplete rollback exits with status 70 and retains its private
  recovery tree for inspection instead of deleting unexpected data.
- Make a bare `sudo plebian-os-provision` act on the installed values of
  `KILIX_CAP_AUTO_INSTALL`, `KILIX_TUI_UTILS_AUTO_INSTALL`, and
  `KILIX_LAND_DESKTOP_AUTO_INSTALL`. The session merge already preserved an
  operator's `0`; the provisioning run now restores it before invoking
  `pleb install` instead of installing the disabled provider behind the file's
  back. An explicit environment value still wins.
- Admit real USB sticks whose controllers report fixed media (`RM=0`) when the
  kernel independently reports `TRAN=usb` or `HOTPLUG=1`. Both USB builders and
  `--list` use the same rule, fixed disks still require `--force` plus typed
  confirmation, and refusals now report transport, hotplug, model, and size.
- Fetch every exact target Git commit during closure selection and compare it
  with the installed Plebian-OS, Pleb, Kilix, and Kilix-95 commit. Component
  downgrades and divergent histories are now reported independently of the
  coordinated release version; `--offline` refuses when that proof is absent.

## [0.1.8] — 2026-08-09

Prepared 2026-08-07 and published 2026-08-09 — see
[`releases/0.1.8-notes.md`](releases/0.1.8-notes.md) and the
[public release](https://github.com/itsmygithubacct/plebian-os/releases/tag/v0.1.8)
for its acceptance record and checksummed artifacts.
Supported upgrade source: **0.1.7**, the immediately previous published
release. The upgrade acceptance required by [UPGRADING.md](UPGRADING.md) has
passed against the closure this release ships: all six gates, in order, on
2026-08-08, upgrading a machine installed fresh from the published 0.1.7 image
(`ec8aa810…`). Plebian-OS then moved on — for that record and for the
provisioner pin-integrity fix below — so **gates 3 and 4, the two that execute
the target release's own code, were re-run against the final release commit
`2f399e8`** and this record names the commit that ships; gates 1, 2, 5 and 6 are
carried from the run against `c7c907d`, which tested the same four component
pins and the same `releases/0.1.8.env`; they cover the starting machine, the
sentinels planted on it, the seven release-controlled keys the closure moves and
this record itself, none of which a Plebian-OS-only change can invalidate. An
earlier run passed against the previous closure but was discarded, because
acceptance then found a blocker in it — a mid-transaction
failure that had rebuilt the engine left `build/previous` naming a collected
generation and both update paths refused the machine — and fixing it moved the
pleb and Kilix pins. The re-run reproduces that exact case: the updater was
failed after a complete engine rebuild, rollback restored the version, refs,
runtime generation, settings and every sentinel byte for byte, no stale
`previous` entry was left behind, and both `pleb update` and `plebian-os-update`
still ran to completion afterwards. The real upgrade and reboot then moved all
five version commands, every coordinated ref and the runtime engine to 0.1.8,
and every sentinel, shared setting and operator session choice survived byte for
byte; full record in
[`releases/0.1.8-notes.md`](releases/0.1.8-notes.md). No direct skip from an
earlier release is supported.

### Added
- `plebian-os-select-closure` — the closure-selection mechanism
  [UPGRADING.md](UPGRADING.md) requires of every release after 0.1.7, and the
  reason gate 4 of the upgrade acceptance was not executable. `plebian-os-update`
  revalidates the release a machine already has, on purpose; nothing selected a
  new one. This does: it reads `releases/<x.y.z>.env` out of the published
  `v<x.y.z>` tag — so the pins are the immutable ones that release was accepted
  with, and a 0.1.7 machine can run 0.1.8's selector out of the tag it is moving
  to — validates the closure whole, and moves every release-controlled key into
  `/etc/pleb/session.env` with one rename. A manifest that is incomplete,
  malformed, still holds a placeholder, pins a branch instead of a commit,
  half-pins the optional Kilix Voice closure, or declares a version disagreeing
  with the release identifier or the release commit's `VERSION`, is refused with
  the reason named. Operator choices — session, provider, storage, kiosk,
  appearance, logging, thermal, audio, network, games, wallpaper, layout — are
  copied through and proven unchanged before anything is written. A selection
  that walks the machine backwards is announced as a `DOWNGRADE`, a write that
  fails part way leaves the previous closure selected and says so, and the
  configuration it replaced is kept under `/var/lib/plebian-os/closure-rollback.*`
  for `--rollback`. RELEASING.md now makes shipping one part of cutting a
  release, so 0.1.9 does not rediscover this.
- `kilix install` — one list of everything installable, the pinned content
  catalog and the coding agents together, with `--update` and `--json`. Reached
  from the Kilix TUI desktop and from the Kilix 95 Start menu, which both drive
  that one command rather than keeping catalogues of their own.
- Prerequisites for the coding agents: `nodejs`, `npm`, and `ripgrep`. None of
  the three agents bundles ripgrep, and all of them search a tree constantly.
- `plebian-os-nvidia-driver` — an optional installer for NVIDIA's proprietary
  driver, put on `PATH` by the provisioner and never run by it. The image stays
  on nouveau, which drives a display on any supported card; this is for machines
  that need CUDA, NVENC/NVDEC, or the full clocks nouveau cannot reach on recent
  silicon. It installs the Debian way — `non-free` package, `nvidia-detect`
  choosing by PCI ID, DKMS so the module survives kernel upgrades, nouveau
  blacklisted by the driver's own maintainer scripts — and never touches the
  `.run` installer from nvidia.com. It **refuses when the hardware is too old**:
  a card steered to a retired legacy series, or reported unsupported, stops the
  run before anything is installed rather than producing a machine whose X
  server will not start. `--check` and `--status` are read-only and need no
  root; `--rollback` returns the machine to nouveau.
- Debian's `non-free` component, enabled by default in the installer preseed and
  in both the snapshot-pinned and live apt sources. `contrib` and
  `non-free-firmware` were already on and neither carries it, so hardware that
  needs a non-free driver — an NVIDIA GPU above all — had nothing installable to
  offer. Enabling a component only makes such packages reachable: the image
  still installs nothing from `non-free` by default, and the mbrola voice
  databases behind read-aloud's quality tier remain a user opt-in.
- `cmake` in the image's build toolchain, on both the preseed and the
  provisioning package paths, which the CPU model runtime needs to build.
- The `kitty-terminfo` package, so `TERM=xterm-kitty` — which every Kilix pane
  advertises — resolves from the system terminfo database and not only from a
  promoted engine build tree.
- The installed system's default desktop is recorded at first boot. Firstboot
  knew which provider it was provisioning and kept that in its own environment;
  the installed system had nothing a user could see or change, so a machine
  came up in whatever desktop the image chose and offered no way to say "start
  in a different one from now on". Provisioning writes that choice through
  `kilix default-desktop`, the same single writer the desktops use. Failing to
  record it is logged and not fatal.

### Fixed

Most of this section came out of a manual review of the released 0.1.7 image on
two machines rather than from a failing test. Each item is fixed in the
component named, and reaches this release through the coordinated pins in
[`releases/0.1.8.env`](releases/0.1.8.env).

- **A failed update that had rebuilt the engine left a machine permanently
  un-updatable** (Kilix, Pleb and this repository). Where an updater parks the
  outgoing Kilix generation while its transaction is in flight is a contract
  with the engine's generation collector, and the three components disagreed
  about it: `kilix --build` recognized a parked generation only under
  `.update-rollback.*/*.entry`, while both updaters parked at
  `.pleb-update.*/previous` and `.plebian-os-update.*/previous`. The nested
  build a transaction runs therefore reclaimed the very generation being held
  for rollback, and the rollback restored `previous` onto a deleted directory.
  Both `pleb update` and `plebian-os-update` then refused to start —
  `refusing unsafe Kilix previous generation entry` — with no way out but hand
  surgery in the build directory. Both updaters now park in the shape the
  collector already anticipates; the collector still honors the two superseded
  shapes so a machine carrying a pre-fix updater survives the update that
  replaces it; and a `previous` entry naming a generation that is gone is
  retired with a warning instead of refused, so an already-wedged machine
  repairs itself on the next update.
- **`sudo plebian-os-provision` always failed on a pinned install** — the
  command `plebian-os-update` recommends for OS-layer changes. The provisioner
  read `PLEB_REF`/`PLEB_BRANCH` from its environment only, and the only thing
  that ever set that environment was `plebian-os-firstboot.service`, which is
  gated on `ConditionPathExists=!/var/lib/plebian-os/provisioned` and never
  runs twice. A re-run therefore fell through to `git pull --ff-only` on the
  detached HEAD every pinned install has, failing after it had already
  rewritten the wallpaper, greeter branding, licence, attribution and the
  password helper. It now reads the pins back from `/etc/pleb/session.env` —
  the file it writes itself and the updater already reads — for every component
  whose checkout it positions, not just pleb, and says which pin is missing
  instead of relaying git's message when there is genuinely nothing to resolve.
  It also reads the **install policy** back from `/etc/default/plebian-os`, the
  file firstboot itself read: the session mode, the passwordless-sudo grant, the
  apt snapshot and the optional components are reconciled on every run, and a
  run that saw none of them reconciled all of them to the defaults. That was
  invisible only because the run always died first; once it completes, a plain
  re-provision of a kiosk image would have dropped its autologin and revoked its
  passwordless sudo at the very end. An explicit environment value or
  command-line flag still wins — that is how policy is meant to change.
- **A re-provision reset every pin it was not handed explicitly.** The two
  fixes above are what exposed this one: a run that reaches its end rewrites
  `/etc/pleb/session.env` — where an installed machine keeps its release
  closure — wholesale, and only the component refs and the install policy were
  read back first. Nothing read back the rest of the closure. A plain
  `sudo plebian-os-provision` on a fresh 0.1.8 candidate install therefore
  dropped `KILIX_DESKTOP_PROVIDER` from `external` to `auto` and blanked eight
  more keys — the pinned Kilix Voice library version, both URLs and both
  checksums, and the Go toolchain version with both architecture hashes — in a
  run that reported success. Nothing broke: the session still came up and the
  next update still exited 0, on a machine whose session defaults now
  contradicted its own `build-info.env` and whose voice media and Go toolchain
  were pinned to nothing at all. The provisioner now restores every
  release-controlled key from the installed configuration, classified by
  `plebian-os-select-closure`'s own list of what a release controls rather than
  by a third hand-maintained one, together with the desktop selection that tool
  preserves as operator-controlled for the same reason. A key the machine
  records no value for is named on the way past instead of silently defaulted,
  and a restored `PLEBIAN_OS_RELEASE_MODE=1` is validated like any other release
  run rather than merely written back. An explicit environment value or
  `--branch` still wins. Where a key is both release-controlled and install
  policy — the apt snapshot, the dictation closure —
  `/etc/pleb/session.env` now outranks `/etc/default/plebian-os`: the latter
  records the install, and selecting a new closure never rewrites it.
- **A re-provision threw away the operator's half of the same file.** The fix
  above kept every release-controlled key across the wholesale rewrite of
  `/etc/pleb/session.env`; nothing kept the rest of the file. On a machine
  carrying operator customizations, a plain `sudo plebian-os-provision` still
  turned `KILIX_CAP_AUTO_INSTALL`, `KILIX_TUI_UTILS_AUTO_INSTALL` and
  `KILIX_LAND_DESKTOP_AUTO_INSTALL` back on over the `0` an operator had set,
  and dropped everything the template does not emit — an appended `PLEB_RESPAWN`,
  a key no component here has ever heard of, and the comment written above them
  — in a run that reported success. No list of operator keys could have fixed
  that, because an operator may put anything in that file. So the render is now
  **merged** into the file the machine already has instead of replacing it: the
  keys this run owns are rewritten, and every other line is carried through
  exactly as it stands, in the order it was already in, so a re-provision that
  resolves what the machine already records leaves the file byte-identical.
  What this run owns is the storage layout it just created (which `--user`
  moves as one unit), the version marker, and anything named explicitly in the
  environment or on the command line; a key nobody classified belongs to
  whoever put it there. A hand-written `NAME=value` outside the shape this
  script writes is left exactly where it is — that is what a login shell
  resolves — and no competing line is written under it. The merged file is
  proved by reading it back before anything is swapped in, the way
  `plebian-os-select-closure` proves its own: if a key would move that this run
  does not own, or the installed file cannot be parsed at all, nothing is
  written and the file stays as it was.
- **Waiting for the Kilix build/update lock was silent.** Both updaters block
  on it deliberately, but printed nothing while doing so; 45 seconds of silence
  reads as a hung command. A contended lock now announces the wait first.
- Kilix 95 Start menu: an opened submenu stays open when the pointer leaves the
  row that opened it. It closes on a click outside every menu, or when another
  cascade entry replaces it.
- **Dictation refused every ordinary shell prompt** (Kilix engine). The
  hidden-prompt guard read "echo off" alone as a password prompt, so the
  microphone was refused in any readline-style shell both at click time and at
  delivery. Only canonical mode with echo off — a real hidden prompt — is
  refused now.
- **`TERM=xterm-kitty` resolved nowhere** (Kilix, and this repository).
  Promoting an engine build installs that build's compiled terminfo entry into
  `~/.terminfo` as part of the same transaction, and the image now also
  installs Debian's `kitty-terminfo`, so strict ncurses programs stop
  reporting an unknown terminal.
- **The voice tooling contradicted itself** (Kilix). `kilix voice doctor`
  printed "kilix-voiced: not found" one line under "daemon: running" whenever
  `~/.local/bin` was off `PATH`; the lazy daemon reinstalled the pinned closure
  on every start from a `PATH`-less context; and a read-aloud-only run treated
  a full install's stamp as stale and reinstalled forever.
- **Nothing in the stack's execution paths carried `~/.local/bin`** (Kilix).
  Panes run non-login bash, so a tool installed at the user prefix was
  "command not found" in the terminal that installed it, and a launcher verb
  trusting `PATH` spawned a tab that died with no message. Every pane shell now
  gets that guarantee, `rollout-resume` became a real resolved launcher verb,
  and a missing tool fails with the path named.
- **Coding agents read as absent from where their own installers put them**
  (Kilix, Kilix 95, kilix-tui-utils). Resolution checks the vendors' landing
  spots after `PATH`, a vendor install must leave something that resolves
  before success is claimed, and a Start-menu launch resolves its program
  before the terminal spawns it — the 0.1.7 review's dead `rollout-resume`
  tab.
- **Two games in every desktop's menu died wordlessly** (Kilix). Minesweeper
  and Solitaire are windows of the bundled desktop rather than catalog
  content, and fell into the games backend's unknown-game exit.
- **A moved component pin reached only fresh machines** (Kilix, Pleb). The
  component installers downloaded to the resolved ref on first use but
  reinstalled an existing checkout from whatever it held; `pleb update` moved
  every component except the one it runs from; and an installed Kilix Voice
  closure was never refreshed. All three now move, report each pinned move
  with both ends and the file or variable that decided it, and say `DOWNGRADE`
  when a move walks an installed component backwards.
- **`plebian-os --version` crashed, then lied** (kilix-tui-utils). It needed a
  curses screen to answer, so it raised over an ssh command or in a pipe; and
  once it answered it read only a development workspace, reporting a
  provisioned machine's components as "not present" or at the wrong version.
  It answers without a screen now and names the directory each answer came
  from.
- **Transcript index labels lost the part that told panes apart**
  (kilix-tui-utils). Commands were clipped at a blind 48 columns from the
  right; labels now spend the terminal's real width and shrink from the head.
- **An accepted CPU build offer did not build** (Kilix Bonsai). The model store
  preflights the toolchain, prices the missing packages into the confirm, and
  reopens chat after a successful build.
- **A microphone test showed a flat bar and said nothing** (Kilix Voice). A
  suspended source is now explained over the level meter.

## [0.1.7] — 2026-08-02

0.1.3, 0.1.4, and 0.1.5 were never stack releases. 0.1.3 and 0.1.4 appeared only
as Kilix and Kilix-95 component `VERSION` markers for their SDK levels, and Kilix
additionally published a `v0.1.4` tag of its own. 0.1.5 was prepared in full —
notes, version mirroring, and a verified pin closure — but never built, accepted,
or tagged. 0.1.6 then reached an unpublished local candidate, but further flash
safety and catalog acceptance fixes landed before publication and invalidated
that candidate's tag and artifact. Their work is folded into this section
rather than shipped under numbers no artifact will carry. 0.1.7 is therefore
the first coordinated release since 0.1.2 and restores one version across all
four repositories; see [RELEASING.md](RELEASING.md). It is the fresh-install
upgrade baseline: older installations are reinstalled, while every later
release must preserve data and settings from the immediately previous
published release.

### Added

- Support **Kilix Cap desktop sessions**. `KILIX_DESKTOP_PROVIDER` gains `cap`
  alongside `auto`, `builtin`, `external`, `command`, and `none`; it downloads
  and locally builds the Kilix-pinned Kilix Cap source on first launch. Kilix
  Cap reads `KILIX_CAP_*`, while external Kilix 95 keeps `KILIX95_*`, so the two
  providers can be configured independently on one image.
- Support **Kilix TUI desktop sessions**. `KILIX_DESKTOP_PROVIDER=tui` selects
  the text-native desktop, and firstboot installs Kilix’s pinned
  `kilix-tui-utils` checkout so the provider and its unified utilities are
  available without a developer checkout. Like Kilix Cap, Kilix TUI inherits
  its exact commit through Kilix rather than becoming a fifth coordinated
  release-core repository.
- Support **Kilix Land desktop sessions**.
  `KILIX_DESKTOP_PROVIDER=land` selects the walkable graphical desktop, while
  first launch clones its Kilix-pinned commit, initializes its recursive
  dependencies, and builds the native executable. Like Cap and TUI, Land
  inherits its immutable source revision through Kilix rather than expanding
  the coordinated release core.
- Route Kilix 95 web links through Kilix's canonical URL dispatcher. Installed
  Chrome, Chromium, or Firefox browsers are preferred; an already-built Chawan
  answers next; the experimental in-pane renderer remains the fallback when
  none is available. Chawan enters that chain only once it exists, because
  this dispatcher is called by other programs and must not block on a
  first-run build.
- Ship the **Chawan text browser**. `kilix chawan` installs it on first use,
  and every desktop offers it: Kilix 95 and Kilix TUI list it, Kilix Cap's
  Study computer starts it when no graphical browser is installed, and Kilix
  Land hangs it on the study monitor. It renders pages as terminal cells and
  draws images with the same Kitty graphics protocol Kilix itself renders
  with, so it works where the in-pane renderer cannot run at all — over SSH,
  on a headless machine, and on hardware with no GPU. The release pins Kilix's
  Chawan fork at commit `b2b2932453b1348be1ca841aaefd9258acdda0c1` and, because
  Chawan requires Nim 2.0 or newer while Debian ships 1.6.10, a Nim 2.2.10
  toolchain by URL and SHA-256; both are verified against the checksums
  upstream publishes, and neither needs root. The dependency manifest adds
  `libssh2-1-dev` and `libbrotli-dev`. Brotli is the encoding most of the web
  now serves; libssh2 buys `sftp://` and nothing else, so an image missing it
  still gets every other protocol — the installer builds libssh2 on request
  and otherwise compiles SFTP out rather than failing.
- Ship **Tmux Manager**. Firstboot installs Kilix's pinned `tmux-tui`/`tmux-cli`
  closure and publishes Tmux Manager plus tmux-cli's `tb.py` as `tb` on `PATH`;
  the Kilix 95 Start menu entry opens it in a new tab, and both are usable
  directly from a shell.
- Provision the complete **Kilix Voice** closure for read-aloud and offline
  dictation. The release pins Kilix Voice commit
  `f05b64a7b2bc25fa9a7e2c3ae1e0b848f04a23f6` (version 0.1.2), the official
  Vosk 0.3.45
  x86_64 wheel from PyPI by URL and SHA-256, and Vosk's small US-English 0.15
  acoustic model by URL and SHA-256. The dependency manifest installs `unzip`
  before the pinned wheel and model archives are extracted. Firstboot executes
  all three installed tools and requires the exact source/library/model stamp,
  runtime library,
  model, provenance, license material, and `dictation=ready` diagnostic; an
  enabled release can no longer silently fall back to read-aloud-only. Both
  firstboot and VM acceptance also synthesize a fixed phrase with real espeak
  and require the pinned Vosk library/model to recognize nonempty text, without
  opening a microphone or playback device.
  The microphone remains local and click-to-talk: no device opens until the
  user invokes dictation. Release VirtualBox guests now expose host audio input
  as well as output so that path is testable (subject to the host's microphone
  permission). `espeak-ng` is the default synthesizer, while `mbrola` supplies
  an optional quality tier; its non-free voice databases remain a deliberate
  user opt-in and plain espeak-ng is the fallback.

- Provision the shared clickable-chrome settings file at
  `~/.local/gpu_terminal/settings.conf` and install `kilix-settings` on `PATH`,
  so the thermal, volume, network, calendar, date/time, battery, pane-memory,
  and game toggles have one source of truth across Kilix, Kilix-95, Pleb, and
  Plebian-OS.
- Install `pulsemixer` (with `alsamixer` as fallback) for the top-bar volume
  widget, placed immediately left of the network/Wi-Fi control.
- Build, verify, and publish Kilix's exact pinned Kilix Temps dashboard and its
  graphics closure during firstboot, so the page-strip thermometer works on a
  clean install without a developer checkout.
- Ship a **headless Media Player backend**. Kilix Amp gains `--headless` and a
  versioned control socket, and the Music terminal utility drives that backend
  instead of shipping a second decoder that would drift from the windowed
  player. `pleb install` builds the pinned player and verifies the Music
  command, so neither one waits for a compile on first use, and the new
  `kilix amp` builds it on demand wherever it is still missing.
- Provision the pinned persistent PTY session manager so panes survive a Kilix
  crash and detached sessions are recovered on the next start.
- Ship **session logging on by default**: the PTY broker that owns each pane
  records that pane's output to a private, bounded transcript under
  `~/.local/gpu_terminal/kilix/state/transcripts`, so a detached, recovered, or
  crashed pane keeps what it printed. Firstboot verifies the delivered default
  rather than setting it, keeping the shared settings file the single source of
  truth. Kitty graphics payloads are elided to a byte-count marker so a pixel
  desktop cannot flood the log; only output is captured, so hidden password
  prompts are not recorded. Disable with `kilix settings --set transcript=off`.
  The transcript tree is bounded by two budgets rather than only a per-pane
  cap: dead-pane logs are compressed with `zstd -3` into a 5 GiB recent tier;
  the oldest are recompressed with `zstd -9` into a separate 1 GiB tier, and
  the oldest archives are dropped only once both are full. Terminal output compresses
  substantially, so the archive retains more history per byte while leaving
  headroom on the release-tested 20 GiB disk, and archiving is lossless. Both
  budgets are configurable from the settings file, `kilix settings --set`,
  the settings TUI, and Kilix 95's Settings app. `zstd` is provisioned for
  it.
- Install **Openbox** as a safety net under Kilix, while routing installed GUI
  applications through `kilix run` so Chromium and other clients remain inside
  Kilix tabs and panes. The graphical session previously had no manager for
  unavoidable native clients. `openbox` is added to both dependency paths and
  `/etc/pleb/session.env` persists `PLEB_WM=openbox` plus
  `KILIX_RUN_ALIASES=1`; `0` remains an explicit native-window opt-out.

### Fixed / hardened

- Pass the resolved Kilix voice data root into the acceptance smoke process.
  Session defaults are sourced as shell variables rather than exported
  environment entries; the old harness therefore raised `KeyError` before its
  real espeak-to-Vosk check even though the installed voice closure was ready.
- Raise the VM builder's combined Debian-install and firstboot wait from 90 to
  120 minutes. Real pinned acceptance showed that snapshot browser/development
  packages can consume most of the old budget before firstboot begins; explicit
  `--timeout` overrides remain available for slower hosts and mirrors.
- Install a root-owned `0644` `/usr/local/share/plebian-os/VERSION` marker
  before first boot and reassert it atomically during provisioning. The
  installed `plebian-os-provision --version` now reports the exact release
  instead of `unknown`; acceptance rejects any future image that regresses.
- Keep Kilix-95's `--version` and `--help` paths independent of its native
  runtime library, while retaining the fail-closed library gate for desktop
  launches. Acceptance now runs all four documented component version commands
  on the freshly installed system and requires the exact coordinated version.
- Make release acceptance clean-build every pinned optional game and app in a
  temporary guest directory, catching broken default targets and missing final
  executables before an image can pass acceptance. Reject a vacuous catalog and
  re-check that each installer result is the selected runnable executable.
- Protect swap-backed disks even when a swap-file path contains a space, tab,
  newline, or backslash. Both USB writers decode Linux's `/proc/swaps` octal
  escapes in one pass, preserving literal escape-looking filename fragments.
- Make the release credential policy explicit in its config:
  `IMAGE_PASSWORD=plebian` and `RANDOM_PASSWORD=0` publish the usable offline
  `pleb` / `plebian` login, while `RANDOM_PASSWORD=1` opts private images into a
  generated one-time password without recording that secret in provenance.
- Keep Kilix visibly identifiable at login by starting the main Pleb session
  maximized and without host decorations instead of using Kilix's content-only
  fullscreen mode. Acceptance now rejects an installed session that would hide
  the page strip and pane controls and look like a plain terminal.
- Make the installed-system and image-builder default the main Kilix instance
  with external Kilix-95 loaded as page 1, the login greeter enabled, and hard
  respawn off. Pin the coordinated release's provider to the 95 flavor, and make
  VM/USB builders honor manifest or environment session choices unless an
  explicit CLI flag overrides them.
- Install the pinned Kilix-95 checkout before the login session starts, so page
  1 loads flavor 95 without falling back to XP or downloading mutable source
  on first use. Export that
  provider, flavor, and exact ref into the main session so later interactive
  launches retain the pinned contract without a false unpinned-provider
  warning. Install the non-secret build provenance as root-owned mode `0644`,
  allowing the normal user session and acceptance tooling to verify the
  selected session contract.
- Align the direct remaster, VM/USB builders, provisioner, documentation, and
  acceptance checks on the private
  `~/.local/gpu_terminal/sources` checkout root. Acceptance now verifies the
  coordinated Kilix-95 checkout as well as the OS, Pleb, and Kilix checkouts.
- Track newly added Kilix submodules, and the content and presenter submodules
  specifically, in the whole-stack update rollback, so a failed update restores
  a coherent submodule state instead of a partially advanced one.
- Cover the Pleb-owned Openbox profile
  (`/usr/local/share/pleb/openbox/rc.xml`) and `/etc/pleb/session.env` in the
  privileged root snapshot and restore lists, and add `/etc/pleb`,
  `/usr/local/share/pleb` and `/usr/local/share/pleb/openbox` to managed-path
  validation, so a failed update cannot leave a new launcher paired with an old
  window-manager profile.
- Migrate an existing `/etc/pleb/session.env` atomically when updating, adding
  the window-manager defaults only when they are absent: an operator's explicit
  `PLEB_WM` — including `none` — or `KILIX_RUN_ALIASES` is preserved.

### Licensing

- License the Plebian-OS layer under MIT.

### Release inputs

- Advance the package snapshot to `20260727T000000Z`, picking up two weeks of
  `trixie-security` / `trixie-updates` movement; the trixie base suite is
  unchanged from 0.1.2's snapshot.
- Retain the Debian 13.5.0 archived netinst (13.6.0 has no stable
  `/cdimage/archive/` URL yet), the 0.47.4 fallback kitty engine (matching the
  pinned fork's declared engine version), and `go1.26.5` (matching the fork's
  `src/go.mod` toolchain). The exact coordinated source closure is recorded in
  [`releases/0.1.7.env`](releases/0.1.7.env).

## [0.1.2] — 2026-07-15

### Fresh-install layout

- Place all four coordinated source checkouts under
  `~/.local/gpu_terminal/sources/{plebian-os,pleb,kilix,kilix-95}` and keep runtime data under
  `~/.local/gpu_terminal/`, with the resolved source/data paths carried through
  builder metadata, firstboot configuration, session defaults, and installed
  provenance.
- Mark Pleb installs launched by Plebian-OS as managed installs, preserving the
  distribution's coordinated storage and provider configuration.
- Make Pleb's complete Kilix dependency verifier authoritative for
  `pleb update`, install a recovery guide with the preferred Plebian-OS
  dependency helper and `libxxhash-dev` fallback, and expose that guide from
  the Kilix-95 Help menu.
- Seed the branded wallpaper only in Pleb's persisted desktop state for
  Plebian-OS/Pleb sessions, independent of the selected desktop provider.
  Provider-owned state is untouched, so standalone Kilix-95 keeps its XP
  wallpaper, and existing Pleb desktop state is never replaced.
- Allocate the shared runtime-data root, every coordinated component root, and
  every Pleb, Kilix, Kilix-95, and Plebian-OS config/state/cache/session/data,
  build, prebuilt, and managed-desktop boundary as user-owned `0700`
  directories before the first provisioning or update lock, cache, or
  provenance probe can create them under a conventional umask. Nested
  boundaries are repaired component by component without replacing their
  contents; linked, escaped, or foreign-owned paths are rejected. Kilix-95 and
  Pleb also reconcile the private boundaries they own on direct launches and
  standalone operations, while genuine external desktop overrides remain
  untouched.
- Reject `sudo plebian-os-update` immediately with recovery guidance, and make
  Pleb validate both fetched and direct-install Go caches before any privileged
  staging. Traversing, linked, loosely permissioned, or unsafely owned external
  cache paths are refused.

### Coordinated release closure

- Serialize firstboot, direct Kilix, Pleb, and whole-stack updates through the
  same validated private Kilix transaction lock. Fork builds atomically
  promote contained `generations/build.*` entries with coherent `current`
  and `previous` links and one exact Kilix-owned source stamp.
- Restore the exact prior generation after any failed or signaled update,
  including same-source rebuilds; retire the legacy duplicate Pleb stamp only
  when the outer transaction commits, and collect only generations that no
  live or protected link references. Both Kitty launchers and the canonical
  source identity must pass bounded probes before provisioning or update can
  commit. Privileged rollback cleanup now reports success after every staged
  path has already moved into place while still surfacing genuine removal
  failures.
- Pin the final Pleb, Kilix, and Kilix-95 commits together with the archived
  Debian installer, package snapshot, verified Kitty fallback, and exact Go
  archives. The closure includes Kilix's current-kitty clickable-chrome rebase,
  content-only fullscreen behavior, matching Kilix-95 help, and Go 1.26.5.
- Include Kilix's fresh-storage bootstrap repair so the verified fallback
  creates its `prebuilt/` parent before publishing `kitty.app`, preventing
  firstboot retry exhaustion on a newly installed data root.
- Give every streamed graphics frame a unique, privately owned transport file
  and retire it only after the terminal engine has consumed it. This prevents
  delayed `SIGBUS` crashes caused by truncating a still-mapped framebuffer and
  bounds both Kilix and Kilix-95 frame/cache churn during long desktop or AMP
  sessions.

### Installer identity

- Added the editable angular-P geek logo, matching desktop wallpaper, and
  GPL-2.0-or-later attribution/provenance records.
- Brand the shared BIOS/UEFI splash, the BIOS title, all normal and accessible
  GRUB themes, and both graphical-installer banners. Bootloader-rendered text
  carries the coordinated Plebian-OS version so release numbers never become
  stale inside artwork.
- Replace Debian's source volume label, “Official” media descriptor, mounted
  READMEs, BIOS help identity/support route, and default English installer menu
  title with versioned Plebian-OS identity while retaining an honest Debian 13
  base description and upstream documentation links. BIOS help now advertises
  the tested 4 GiB RAM / 20 GiB disk baseline, first-boot network requirement,
  and the correct media and installed build-manifest paths.
- Validate exact PNG contracts, preserve Debian's original GTK initrd as an
  exact prefix with a deterministic three-file overlay, and refresh every entry
  in Debian's existing ISO media-check manifest after all remaster mutations.
- Install the matching desktop wallpaper as a root-owned OS asset, select it
  only for Pleb sessions without existing desktop state, record its build-time
  hash, and carry future artwork revisions through transactional self-update.
- Override Debian 13's LightDM GTK greeter with that same Plebian wallpaper,
  disabling per-user background substitution so failed-firstboot recovery and
  normal non-kiosk login screens retain the distribution identity.
- Ship the artwork attribution and complete GPL version 2 text on installer
  media and installed systems, record their hashes, and update or roll them
  back with the same OS-layer transaction as the wallpaper.
- Bridge upgrades from v0.1.1's immutable seven-file updater explicitly: the
  first update deploys the new scripts and a required second update transaction
  runs the eleven-file manifest and installs all four new payloads; updater
  state seeding occurs only after the complete stack commits.
  Configuration-preserving reprovisioning retains a strict validated-checkout
  recovery path without making bare sudo safe. This records the historical
  0.1.1-to-0.1.2 behavior only; the path is retired now that 0.1.7 is the
  fresh-install upgrade baseline.

## [0.1.1] — 2026-07-12

This is the first publishable coordinated release. It supersedes the incomplete
`v0.1.0` candidate without moving or reusing that tag.

### Security and safety

- Replaced noninteractive known passwords with printed, randomly generated
  per-image credentials; builders refuse the shipped password when enabling
  SSH. Existing VirtualBox machines now require an explicit `--replace` gate.
- Made the password-change helper a locked, one-time transition away from the
  shipped credential and retire its narrow sudo grant after use. Provisioning
  no longer follows a user-controlled `~/.dmrc` symlink as root and always
  reconciles kiosk and passwordless-sudo off states.
- Made installer `late_command` fail closed, bounded firstboot retries, and
  added systemd cleanup for temporary provisioning privileges.
- Extended both USB flashers' protected-disk graph to EFI, `/usr`, `/srv`,
  active swap, and every member below RAID/device-mapper stacks. ISO output is
  staged atomically and must retain BIOS and UEFI boot entries before replacing
  an existing artifact.

### Reproducibility and lifecycle

- Added a complete `0.1.1` release closure: archival Debian netinst URL and
  checksum, Debian Installer plus firstboot apt snapshot, immutable component
  refs, exact Go archives/checksums, and complete runtime/build provenance.
- Pinned downloaded Go archives by architecture and made their replacement
  rollback-safe. The Debian CD fallback signing key is now checked against its
  full fingerprint, and concurrent ISO-cache downloads are serialized.
- Hardened stack updates with a shared lock, clean-checkout enforcement,
  pre-sudo hash binding, and an outer recovery transaction that restores the OS
  layer, checkout positions, engine artifacts, and Pleb install outputs after a
  failure at any update boundary. Session restart is now explicit opt-in.
- Moved Pleb/Kilix state to XDG state/config locations, made first-run forks
  version-aware, and aligned the external Kilix 95 provider with the bundled
  desktop contract and shared SDK version.

### Build and verification

- Removed the duplicate Python preseed environment writer; remastering now
  produces one authoritative firstboot configuration and matching build-info.
- Made the release acceptance image inherit every immutable manifest pin while
  remaining clearly non-publishable, raised the release-tested build baseline
  to 4 GiB, and detect exhausted inactive firstboot attempts immediately.
- Made snapshot-pinned installer setup create its apt generator directory before
  staging the validity-policy hook, preventing an early-command abort in a real
  Debian Installer boot.
- Completed the system build dependency closure for the pinned Kilix fork,
  including its image/color, crypto, xxHash, SIMDe, and Wayland headers and
  protocol definitions.
- Bounded Kilix Go package compilation by default after real 2 GiB acceptance
  testing exposed repeatable compiler OOM kills in a generated dependency.
- Made shell USB builds fresh by default; reusing an ISO is now an explicit
  `--iso`/`--reuse-iso` decision. Fixed the USB-to-VM acceptance wrapper to
  include SSH intentionally and use matching secure credentials.
- Added behavioral regressions for privilege boundaries, symlink attacks,
  update rollback, exact pins, source/provider parity, input validation,
  destructive-operation gates, and multi-parent disk safety, plus CI test
  workflows for all four repositories.

## [0.1.0] — withdrawn release candidate

The coordinated `v0.1.0` tags were created before their release manifest and
integration boundary were valid. They are retained as immutable history but
must not be used to publish an image; release mode now rejects that incomplete
manifest. The notes below describe that candidate.

First coordinated, versioned release of the Plebian-OS stack.

### Added
- Shared `VERSION` (0.1.0) across plebian-os, pleb, kilix, and kilix-95, recorded
  into every image as `PLEBIAN_OS_VERSION` and reported by each component's
  version flag.
- `releases/0.1.0.env` release-pin manifest and `PLEBIAN_OS_RELEASE=<ver>` build
  plumbing, so a release image pins every moving component to its `v0.1.0` tag.
- OS-layer self-update: `plebian-os-update` now refreshes the deployed
  provisioner, dependency installer, and update helper from a pinned plebian-os
  checkout before updating pleb + kilix (`PLEBIAN_OS_REPO` / `PLEBIAN_OS_REF`).
- `PLEBIAN_OS_APT_SNAPSHOT` to pin the first-boot apt closure to a
  snapshot.debian.org timestamp, plus a recorded installed-package manifest
  (`/var/lib/plebian-os/packages.list`) for build provenance.
- Post-provision **acceptance verification** in the VM builder (`build_vm_image.py`
  / `acceptance-vm.sh`): after firstboot it checks the provisioned marker,
  Pleb xsession, `session.env`, LightDM default, kilix engine, and update helper
  over SSH (honoring an overridden `KILIX_DIR`); `--no-verify` skips it.
- kilix's **builtin desktop now honors `KILIX_DESKTOP_FLAVOR`** (95/xp) — palette,
  title-bar/taskbar gradients, and Start button — matching the external Kilix 95.
- The optional `uv` installer is now **pinnable and integrity-verified**
  (`PLEBIAN_OS_UV_VERSION` + `PLEBIAN_OS_UV_INSTALLER_SHA256`) instead of a blind
  `curl | sh`.

### Security / defaults
- Default credentials are **user `pleb` / password `plebian`** (overridable with
  the builders' `--password` or a custom preseed) so a fresh install is usable out
  of the box. The **ISO/USB install ships no ssh-server** (nothing network-reachable
  with the weak password) and the **Kilix 95 desktop shows a persistent tray
  notification** prompting the user to change it on first run, until the password is
  no longer `plebian`. This is backed by a narrow root helper (`plebian-os-passwd`)
  + a scoped NOPASSWD sudoers rule — the desktop can verify and change the password
  without any general passwordless sudo.
- The **VM builder** additionally installs `ssh-server` (for its loopback
  provisioning watch and `ssh -p … 127.0.0.1` access) and, under `--yes`, ships the
  default `plebian` password — so a `--yes` VM runs sshd with weak credentials on a
  host-loopback forward. Keep the forward local, pass `--password`, or boot the
  desktop (which nags); a `--session shell` VM has no desktop nag. `remaster-iso.sh`
  only warns on the default password, never refuses.
- `--kiosk` now enables pleb's **hard respawn** (`PLEB_RESPAWN`) and pins the
  user's remembered LightDM session to Pleb (`~/.dmrc` + AccountsService), so a
  stale remembered session can't override the seat default on the appliance.

### Fixed / hardened
- USB flasher (`make-usb.sh`, `build_usb_image.py`) now recognises the running
  root disk on btrfs/subvolume layouts — previously the `[subvol]` suffix on
  `findmnt` output defeated the root-disk refusal — and `--force` against a
  non-removable disk always requires typed confirmation even with `--yes`.
- Interactive-disk builds strip *all* `d-i partman*` directives, so the
  installer always prompts for the target disk regardless of which partitioning
  keys a preseed carries.
- The temporary provisioning sudoers grant is now removed on signals as well as
  normal exit, and cleared before every first-boot attempt.
- install-deps and the preseed share one Recommends policy
  (`--no-install-recommends` ↔ `pkgsel/install-recommends false`), so both
  provisioning paths install the same closure.
- The build-time test-credential guard fires on the weak repository password
  independently of the ssh-server task, and `build-info.env` records the full
  runtime configuration (`PLEBIAN_OS_KIOSK` / `USER` / `NOPASSWD_SUDO` /
  `INSTALL_UV` / `DESKTOP`) that was baked into the image.
