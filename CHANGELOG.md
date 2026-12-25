# Changelog

## Unreleased

### Destructive sync protection

- **Fail-closed sync planning.** A sync whose dry-run planning command fails
  (nonzero exit, or error/critical lines in its output) aborts instead of
  reading the missing output as an empty plan. An unknown plan is never a
  safe plan: `--dry-run`, normal push/pull, both panel preview endpoints and
  both panel execute endpoints refuse, explain why, and run no real sync —
  and `--yes` cannot bypass a planning failure. Previously the planning
  helper discarded rclone's exit status, so a failed remote could look
  exactly like a tree with nothing to delete.
- **Guards revalidate under the lock.** Every execution now follows one
  sequence: take the sync lock, re-run the safety guards under it, regenerate
  the plan, verify planning succeeded, compare against the approved
  fingerprint, and only then sync. A guard that passed before the lock means
  nothing once another operation can hold the store. Every exit path — guard
  refusal, planning failure, stale fingerprint, sync failure, success —
  releases the lock. Initial previews stay read-only and unlocked.
- A sync that would delete files now requires explicit approval on every
  surface. The CLI shows the full preview — what would upload or download
  and exactly which files would be deleted on the far side — then asks for
  confirmation at an interactive terminal; non-interactive runs refuse
  unless `--yes` opts in explicitly. Non-destructive syncs run as before,
  with no added friction, and `--dry-run` is unchanged.
- The panel's Push/Pull buttons follow review → confirm → execute: a
  structured plan (direction, counts, affected paths, destructive flag) is
  rendered for review; only when files will be deleted does a danger-styled
  confirmation appear, explaining the consequence before the button.
  English and Portuguese labels included.
- Stale approvals never execute: before running, the operation re-runs its
  guards under the sync lock, regenerates the plan from the same dry-run
  invocation shape, and compares it against the approved fingerprint. A
  changed plan is refused and re-presented for review — the CLI prints the
  updated preview, the panel re-renders the review. The lock is released on
  success, refusal, cancellation and interruption alike.
- The raw panel commands (`cloud.push`, `cloud.pull`) keep working but
  refuse destructive syncs without approval; previews and approvals flow
  through the structured endpoints instead. All existing safety mechanisms —
  foreign-account refusal, change-number regression, divergence checks, the
  lock and its stale takeover, the operations.log exclusion — run ahead of
  any confirmation and apply to previews too.
- Terminology correction from the previous entry: the restore check reports
  `backup source checked: N file(s), SIZE`. The old `verified:` wording could
  imply restored game files had been verified; ember inspects the backup
  source only and says exactly that.

### Save management

- **Post-restore verification.** Before restoring, a title's backup tree is
  inspected: file count, total bytes, zero-byte files, and anything that
  cannot be read. An unreadable file is an unambiguous corruption signal —
  restoring from it would write garbage back into game directories — so it
  refuses the restore before the snapshot or ludusavi runs, names the files,
  and points at the re-backup command. A missing title directory only warns:
  the directory name matching the title is an assumption, and ludusavi's own
  state decides what a restore can use. Every successful restore reports and
  records `backup source checked: N file(s), SIZE` in its output and history
  entry.

## v0.10.0-beta.2

### Save management

- The CLI and the panel now share one save-operation layer: a single ludusavi
  invocation shape, one snapshot decision, one restore sequence. The
  pre-restore snapshot protection introduced for the panel in v0.10.0-beta.1
  previously existed only there — `ember cloud restore <Title>` restored
  without snapshotting the current saves. Both surfaces now snapshot into
  `<store>/ludusavi-pre-restore/<Title>` first, and a snapshot that fails
  while saves exist aborts the restore on both.
- An interactive `ember cloud restore` (no title named) takes no snapshot —
  there is no title to snapshot — and now says so instead of implying
  coverage.
- Save operations report the stage at which they failed: `validating`,
  `snapshot`, `backup`, `restore` or `completed`.
- **Operation history.** Every named backup and restore — CLI and panel
  paths alike — appends to `<store>/operations.log`: UTC timestamp,
  operation, title, outcome, and a detail (a restore's names its snapshot
  path, so undo is one `--path` away). `ember cloud history [n]` prints the
  newest operations first; the panel's Saves tab carries a History button.
  The log is excluded from sync: mirroring one append-only file between
  machines would last-write-wins each other's history, and a machine's own
  operations are local truth. The log keeps its newest 1000 records; past
  the cap it is rewritten with only those, which also drops any malformed
  lines. A history limit below 1 is clamped, not silently empty.
- **Batch backup.** `ember cloud backup --all` backs up every title the save
  scan detects, one captured ludusavi run per title. A failing title does
  not abort the rest: the run reports `N backed up, M failed`, exits
  non-zero when anything failed, and each title is recorded individually in
  the history log.

### Panel and CLI consistency

- Cloud operations driven from the panel (`cloud push`, `cloud pull`,
  `cloud conflicts`, `cloud gc`, `logs save`) now report the CLI's actual
  exit status. They previously wrapped the CLI output and always answered
  success, so a failed sync or a refused push rendered as if it had worked.
- Failed cloud operations render with the failure style in both the Saves
  tab and the Cloud tab.

### Cloud sync

- `ember cloud push --dry-run` and `ember cloud pull --dry-run` preview a
  sync before it happens: what would upload or download (new or modified),
  what would be deleted on the far side, and an explicit nothing-was-changed
  confirmation. The panel's Saves tab carries a Preview button running the
  push preview. The safety guards (foreign accounts, change-number
  regression, divergence) apply to dry runs too, so a preview cannot be used
  to slip past a refusal.
- One sync at a time: push and pull take a lock outside the synced tree. A
  second sync while one runs is refused by name; a lock whose writer is gone
  (an interrupted sync) is stale and taken over on the next run. The lock is
  released when the sync finishes, so sequential and panel-triggered syncs are
  unaffected.
- Fix: the remote change-number guard read the app's directory instead of its
  `cn` file, so the remote change number always resolved to 0 — the push
  side never refused a newer remote, and the pull side refused every pull
  from a machine with any saves. Both directions are fixture-covered now,
  proven red against the pre-fix code.

### Tests

- New `tools/test_save_restore.sh`: an end-to-end fixture with a stub
  ludusavi covering the snapshot gate — a failed snapshot aborts the restore,
  a clean snapshot proceeds and lands in the sibling tree, zero detected
  saves proceeds. Proven red against the pre-fix tree.
- `tools/test_panel.lua` is now self-contained: it seeds the minimal
  config.yaml the panel manages (a scratch HOME has none), and refuses to
  run under `EMBER_CLOUD*` overrides, which would beat the fixture's config
  and point the cloud checks at the host's real remote.
- `nix flake check` now runs the CLI fixtures (`cliFixtures`): the UI
  parsers, the panel host commands, and the save-restore safety path, all
  against the real `ember.lua` in the sandbox.

## v0.10.0-beta.1

### Saves tab

- Per-title **Restore**, behind an inline confirmation. Before restoring, the
  host snapshots the current saves into `<store>/ludusavi-pre-restore/<Title>`
  — a sibling of the backup store, because ludusavi folds repeated backups of
  a title into one entry, and snapshotting into the store would destroy the
  very backup the restore applies. A snapshot that fails for a real reason
  aborts the restore; zero detected saves proceeds, since there is nothing to
  protect either way.
- `cloud status` now excludes every `ludusavi*` tree from both sides of the
  local-vs-remote comparison, so pre-restore snapshots stay invisible to save
  accounting exactly like backups do.

## v0.10.0-beta

### Doctor

- New `client binary` line: the client branch the updater runs (steamrt64, or
  the 32-bit sentinel), the newest build it reported installing, and an ELF
  class check against the core. A class mismatch makes ld.so refuse the
  library before any hook runs, and every symptom downstream looks like an
  installer fault.
- Sandboxed clients are named: a flatpak or snap install now reports why ember
  cannot inject — the audit library must load into the client process, and the
  sandbox is not that process — instead of only listing process names.
- The configured cloud remote is probed once (`rclone lsf`, five-second
  ceiling) so an expired token surfaces in `doctor` instead of mid-push.
  `EMBER_DOCTOR_NO_NET=1` skips the probe for offline runs.
- A world-readable `config.yaml` is tightened to 600 on the spot, so installs
  predating the core fix repair themselves.
- The `patterns` verdict reads the log in order: an abort followed by a clean
  start and no further pattern failures reports resolved instead of convicting
  every run since the first stale catalog.

### Updates

- `ember-manifest.json` can carry `steam_client_verified_build`; `ember update`
  prints a note when the installed client build differs from it. This release
  seeds it with the build the current catalog resolves against on a real
  client.
- The NixOS pointers in `update` and `uninstall` no longer assume a `~/nixos`
  checkout: they say what to change, not where it lives.

### Cloud saves

- `ember cloud backup [name]` and `ember cloud restore [name]` shell out to
  ludusavi for save discovery across Steam, Lutris, Heroic and non-Steam
  launchers. The CLI package ships ludusavi on NixOS; elsewhere it must be
  installed. Transport stays rclone — no provider credentials move into ember.
  Backups land in `~/.config/ember/cloud/ludusavi`, so `cloud push`/`pull`
  carry them like any other save data; an explicit `--path` overrides.
- The control panel gains a **Saves** tab: detected titles with real names and
  sizes (ludusavi's manifest database, not app ids), a Backup button per
  title, and Push / Pull / Status beside it. Restore is not in this iteration.
  Scans are previews (`ludusavi backup --preview`) and write nothing.
- `cloud status` no longer counts the ludusavi backup subtree as save apps, on
  either side of the local-vs-remote comparison.

### Security

- `config.yaml` (app tokens, CD keys) and its directory are written owner-only
  now: the core tightens all three write paths, and the installer chmods after
  editing.

## v0.9.7

### Pattern catalog

- Refreshed the x86_64 pattern catalog for the December 2026 Steam client
  update. `CUser` member layout shifted by +0x38 (compat manager
  0x4D18 → 0x4D50, license list 0x2620 → 0x2658, pending-license count
  0x251C → 0x2554), invalidating four signatures
  (`CUser::m_CompatManager`, `CUser::ProcessPendingLicenseUpdates`,
  `CUser::NotifyLicensesUpdated`,
  `IClientUser::IsUserSubscribedAppInTicket`). On the new
  `steamclient.so` the core aborted with `Required pattern ... not found`
  after injection, so nothing was hooked and added games stopped
  unlocking until the core was rebuilt.

## v0.9.6

### Live additions

- Importing a game while Steam runs now shows it in the library without a
  restart, on clients whose appinfo cache is sharded. The hot-add
  provisioning refresh was gated on a monolithic `appcache/appinfo.vdf`;
  with a sharded cache the gate returned empty, added apps were never
  refreshed, stayed metadata-pending forever, and the publish step spliced
  into a vdf that does not exist — so live additions silently did nothing
  and only a restart delivered them. The refresh now runs regardless, and
  the publish step delivers through the prepared base (package 0 + license
  reconciliation); the client fetches the app's appinfo via PICS, which the
  provisioned cache answers.

## v0.9.5

### Library visibility

- Added games now reach the library after a restart even when the boot-time
  live appinfo request is deferred. That request is the only step that loads
  added apps into the running client, and it was always deferred at startup
  because the client's app manager latches at the first IPC frame after login;
  once license processing completed the deferred request died for the whole
  session, so the games were provisioned into ember's cache but never shown.
  The pending request is now retried from the latch itself.

## v0.9.4

### Stability and log hygiene

- The DLC snapshot no longer aborts on the first invalid cache pair: a
  rejected pair is skipped, the remaining apps are collected, and the
  set is re-collected after every async provisioning pass. One stale pair
  could empty the discovered DLC set at boot, and the ticket stamp reads
  that set — the cause of the recurring `failed to update ownership
  ticket (Access Denied)` on installed pack DLCs (Cyberpunk's
  2060310/2138330/2441600).
- A missing monolithic `appinfo.vdf` is no longer reported as a boot
  fault: the client stores appinfo in `appcache/appinfo/` shards, and the
  log names that layout instead (CM/PICS provisioning stays active).
- `ember doctor`'s ownership check works again: the core logs
  `Ticket: Captured SteamID` at the capture site — the string the check
  has grepped for since the core replacement dropped it.
- Config loading no longer errors on empty `DlcData`/`DenuvoGames` keys
  (optional containers; the shipped default leaves them empty), and the
  remaining `Missing key(s)` notify names the keys.
- The IPC frame trace moved from INFO to DEBUG (it was 99.5% of the log),
  and the log rotates at 32 MB instead of growing without bound.
- Removed the vestigial `SteamUI::BuildCompleteAppOverviewChange` pattern:
  no consumer reads it and it is not resolvable in the current client, so
  its "dependent feature disabled" warning no longer fires every boot.

## v0.9.3

### Steam client 1797451042

- Re-derived the pattern catalog against the 2026-12-17 Steam client
  (steamclient.so build id 59231c09, steamui.so 649409cc). The update
  invalidated eight required signatures, which aborted the catalog on
  startup and left Steam running unmodified with ember inert. The new
  entries restore every hook, along with the optional ownership, compat
  manager, license-refresh, manifest-dependency and appinfo-cache
  locators whose members moved.

## v0.9.2

### Control panel

- The Games import file picker no longer defaults to `*.lua`: Steam's
  CEF dialog turned the picker's `accept` list into one filter per
  extension and selected the first, hiding `.zip` files until the
  filter was switched by hand. The picker is now unfiltered, so
  `.lua` and `.zip` files show together; anything else picked is
  rejected by the panel (and re-checked host-side).

## v0.9.1

### Uninstall and package-manager ownership

- `ember uninstall` is no longer destructive: it removes the launchers,
  user units and payload, but keeps imported apps, config, the manifest
  store and cloud saves. The new `ember purge` (also
  `ember uninstall --purge`) is the absolute nuke behind a typed
  confirmation.
- On Arch systems where ember comes from the axioncs pacman repository,
  uninstall and update refuse to self-manage and point at pacman,
  doctor labels the launcher source `pacman`, the reported version
  comes from pacman, and the script installer refuses to shadow a
  pacman-owned install. Same guard shape as the NixOS module.


## v0.9.0

### Control panel

- In-panel control surface for the running client: Status (grouped doctor
  checks), Config (schema-driven, host-validated, per-field results),
  Games (chunked .lua/.zip import up to 64 MiB with progress, resume and
  cancel; confirmed remove), Cloud saves (status, conflicts, confirmed
  blob cleanup), About (both channels' latest versions, scrubbed log
  bundle, CSS themes with a bundled example).
- Settings shell with icon sidebar, keyboard focus trap, aria-live
  results and reduced-motion/responsive support. Gamepad focus-tree
  registration remains a stretch goal.
- Host results are checked end to end: the panel poll loop, the CDP
  client's reply extraction and the agent's queue handling were hardened
  so failures surface in the panel instead of silently succeeding or
  vanishing. The UI agent now waits for the client indefinitely under
  systemd instead of exiting on its startup grace windows.


## v0.9.0-beta.13

### UI agent

- The watch agent no longer exits on its idle/gone grace windows when it
  runs under systemd (detected via INVOCATION_ID). A fresh agent used to
  give up after 120 s if Steam had not launched yet, leaving the panel
  and badge watcher dead until the service was restarted by hand; it
  now waits for the client indefinitely and survives long quits.
  Launcher-started agents keep the previous bounded waits.


## v0.9.0-beta.12

### Control panel

- Fix host results resolving as undefined in the panel poll loop (the
  result was deleted from the results map before being passed to the
  waiting promise). Remove, import and config outcomes now reflect what
  the host actually did.
- Import cap raised to 64 MiB with 64 KiB chunks and 16 queued per tick
  (about 1 MiB per agent tick); the CDP reply cap rises to 8 MiB. Large
  game archives import with progress instead of "file too large".
- Config gains core toggles the panel previously hid: ExtendedLogging,
  PatternCache, AsyncProvision, InjectAllAdvertisedDlc, NotifyInit and
  WarnHashMissmatch. SmartTickets is a flags field, and
  AchievementOwnerId and DepotLanguages have no consumer in the core, so
  those stay out.


## v0.9.0-beta.11

### Control panel

- Games import is chunked and staged on the host with progress, resume and
  cancel, so archives beyond ~48 KiB import instead of vanishing into the
  CDP reply-size ceiling. Import and remove results show the host's own
  output, and Remove asks first.
- Settings shell: icon sidebar, grouped Status checks, schema-driven Config
  with per-field results, a Cloud pane with confirmed blob cleanup, and
  About with both channels' latest versions and the bundled example theme.
- Config writes are validated per key on the host (bool values, LogLevel
  0-6, the known key set); refusals surface in the panel instead of a
  false "Saved".
- The CDP client's extracted evaluate value is sized from the reply length
  instead of a fixed 64 KiB buffer that silently truncated large results.


## v0.9.0-beta.10

### Control panel

- The Games tab renders the agent-pushed game list, like the other read tabs,
  instead of a page request whose stale result left it on “No added games”.

## v0.9.0-beta.9

### Control panel

- New Games tab: lists every imported app with its script and a Remove button,
  and imports a `.lua` or `.zip` from a file picker. Lua scripts are stored under
  their first app id so Remove and the CLI agree on the filename.
- About reads the installed version from the Nix store path when there is no
  data-dir `VERSION`, so it no longer says `unknown` on NixOS.

## v0.9.0-beta.8

### Control panel

- About uses the pushed version/channel data even when this install has no local
  `VERSION` stamp (NixOS), and shows `unknown` for the installed version instead
  of falling back to the queue and rendering “No data”.

## v0.9.0-beta.7

### Control panel

- Read-only tabs are fed by host push: the agent sends doctor, config, version and
  cloud status every few seconds, and the panel renders that instead of waiting on
  a page request. This removes the stale-result race that left every tab on “No data”.
- Panel request ids are namespaced by the session token and stale queue/results are
  cleared on injection.

## v0.9.0-beta.6

### Control panel

- The menubar button sets `-webkit-app-region: no-drag`. Steam's menubar is a
  window-drag region; without this the button paints and the overlay opens only
  through scripted clicks, while real pointer events go to the window.

## v0.9.0-beta.5

### Control panel

- Click handling matches the button's geometry instead of the event target.
  Steam covers the menubar with a transparent layer, so the target is not the
  button even when the pointer is on it; the panel now opens on a real click.

## v0.9.0-beta.4

### Control panel

- The button is styled before the first click, so it no longer renders with the
  browser's white default.
- Menubar pointer events are captured at the document, so a click opens the
  panel even when Steam's own menubar consumes the event first.
- The agent lock retries around the pid-write window and cleans a dead lock.

## v0.9.0-beta.3

### Control panel

- The menubar control is a small `e` that blends into Steam's bar instead of a
  labelled button.
- A restarted agent re-injects the panel under its new token, replacing a stale
  instance; this is what made clicks appear dead after an agent restart.
- The agent lock uses atomic `mkdir`, so two watchers cannot run at once.

## v0.9.0-beta.2

### Control panel

- The UI agent now waits for Steam to return after a client restart instead of
  exiting; a re-exec during startup no longer leaves the panel unloaded for the
  rest of the session.

## v0.9.0-beta.1

### Control panel (beta)

- `ember ui watch` now injects a control panel into Steam's shell: a menubar
  button and an overlay with Status, Config, Cloud saves and About tabs.
- Config edits write `config.yaml`; status renders `doctor --json`; the cloud
  tab exposes status, conflicts and a dry-run blob sweep; About shows installed
  and latest versions, saves a scrubbed log bundle, and loads CSS themes from
  `~/.config/ember/themes/`.
- Commands travel through a token-gated localStorage queue; the page never gets
  a shell, a path or the CDP connection. Unknown commands are refused.
- Keyboard: Escape closes, Tab moves focus; labels are localized EN/PT-BR.

## v0.8.8

### Updates

- `programs.ember.channel = "stable" | "beta"` selects the pinned stable
  artifact or the separate beta package; an explicit `package` still wins.
- The release workflow marks `-beta` tags as pre-releases, validates the
  manifest's channel against the tag, and writes release notes from the
  matching CHANGELOG section.

## v0.8.7

### Updates

- `ember update [--check] --channel beta` selects the newest `-beta` tag;
  stable remains GitHub's `latest`. The installer accepts `--channel` and
  records it in `install-flags` so an update replays the chosen channel.
- The release manifest carries `channel`, and beta tags are published as
  GitHub pre-releases so stable lookups cannot pick them up.

## v0.8.6

### Updates

- The detached payload updater now follows the real release shape: it reads
  `ember-manifest.json`, downloads the `tar.gz`, verifies its sha256 and
  replaces `ember-core.so` and `ember-library-inject.so` only. It no longer
  looks for the retired repos or a zip layout the release never published.
- The dormant client-hash update check points at `axioncs/ember-core` instead
  of a repository that does not exist.

## v0.8.5

### Updates

- The release publishes `ember-manifest.json` next to the tarball: tag, version,
  size, sha256 and both download URLs. GitHub serves it at
  `releases/latest/download/`, so `ember update --check` no longer has to parse
  the API, though it falls back to the API for older releases.
- `ember update` runs the installer from the release tag it found, not from the
  moving `main` branch.

## v0.8.4

### Diagnostics

- `ember logs save [path]` writes a `tar.gz` containing ember, UI-agent and
  Steam logs with home paths, account ids, SteamID64, emails, IPv4 addresses and
  token/session lines scrubbed. Config directories and token files are never
  collected.

## v0.8.3

### Cloud saves

- `ember cloud gc` lists blobs no manifest references, and `--apply` removes
  them. Blobs referenced by an in-flight staged batch are kept, and a manifest
  that cannot be parsed aborts the sweep instead of deleting live bytes.

## v0.8.2

### Cloud saves

- `ember cloud conflicts` lists saves whose local and remote copies have the
  same change number but different bytes.
- `ember cloud resolve <account>/<app>/<path> local|remote` keeps the rejected
  side under `conflicts/<file>.<stamp>.local`, records the choice, and applies
  the chosen side. Conflict copies older than 30 days are pruned.
- `ember cloud push|pull` refuse to sync while a divergence is unresolved.

## v0.8.1

Core commits `58beff4`, `acc557e`, `f49631b`; ember's CLI, flake and installer changes since `v0.8.0`.

### Cloud saves

- Upload batches are staged before publication: PUTs write to `.ember/staging`,
  the batch commit verifies blobs and publishes them, and a failed or interrupted
  batch is discarded. A change number advances only after a successful commit and
  never moves backwards.
- `ember cloud push|pull` compares per-app change numbers on both sides and
  refuses a sync that would roll one back, with the recovery command printed.
- `rclone sync` excludes local staging so in-flight bytes never reach the remote.

### CLI and config

- `ember doctor --json` emits the same checks as a stable JSON schema;
  `ui watch` parses both argument orders.
- The `API` command channel now defaults off when the key is absent, and the
  config template states the real runtime path, the no-op `SafeMode` key, the
  optional `ManifestPins` map and the CLI-only cloud keys.

## v0.8.0

Release scope: ember-core commits `b5986b9`, `8809a1c`, plus the CI fixes on
top of them; ember's flake, installer and CLI changes since `v0.7.9`.

### Core

- Cloud saves for added apps now deliver answers on the CM receive path instead
  of relying on the send side alone, with locally incremented change numbers and
  one `Cloud` switch. The inherited `DisableCloud` key is gone.
- Re-uploading unchanged save bytes now returns a successful PUT instead of an
  HTTP 400. A 400 on one file aborted Steam's whole upload batch, which is what
  broke Celeste's cloud sync.
- The ticket path no longer touches apps the account owns.
- Steam's remote-debugging marker resolves the client's real Steam root instead
  of a hardcoded path.

### Launch model

- `steam` / **Steam** remains the distributor's untouched client.
- `steam-ember` / **Wired Steam** is the ember-enabled launcher. The installer
  no longer patches packaged desktop entries, and an older shim install is
  restored on upgrade.

### Packaging and CI

- The release job builds the artifact from the core tag of the same name and
  refuses to publish when the artifact hash drifts from the pin.
- The installer functional test and the core test suite run on every change.
  Both had defects in their test harness: the stub `make` ignored `install.sh`'s
  `-C`, and the optional-locator test exited 2 on machines with no Steam client.
- The published artifact is pinned in `flake.nix` only after a tag has built.
  Until then the flake builds from source.

### Acceptance before tagging

Celeste (app 504230) must finish an upload with `Upload complete, result OK` in
`cloud_log.txt` and no `PUT ... rejected` line in `~/.ember.log`.
