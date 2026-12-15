# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

airlock is a macOS-only zsh CLI: one encrypted APFS sparsebundle per client, mounted at `~/clients/<client>`, with every shell started inside a generated Seatbelt (`sandbox-exec`) profile so the client's processes (Claude Code included) cannot see other clients or the real `$HOME`. README.md is the user documentation's entry point, with the guides in docs/ (usage.md, network.md, backup.md, how-it-works.md, releasing.md); docs/ROADMAP.md lists planned work; docs/SECURITY-PLAN.md holds the threat model, the findings (F1, F2, …) and the staged hardening plan. Security changes should reference the finding they address.

Everything is plain zsh with no dependencies, except `airlock-proxy` (`proxy/`, Go, standard library only), which `scripts/build-proxy` compiles into `libexec/`. Only network control (`airlock net`) needs it.

## Checks

```zsh
# syntax (CI: both workflows)
for f in bin/airlock share/*.zsh share/bin/* share/completions/_airlock get.sh install.sh raycast/*.sh menubar/build.zsh menubar/make-icon tests/*.zsh; do zsh -n "$f"; done
# smoke test, runs anywhere (CI: release.yml on ubuntu)
zsh bin/airlock help >/dev/null && zsh bin/airlock version
mkdir -p "$HOME/clients/ci" && zsh bin/airlock profile ci   # prints the generated Seatbelt profile
# repository scan tests, run anywhere and touch nothing outside a temp dir (CI: test.yml)
zsh tests/scan.zsh
# commands inside a workspace that need no volume (CI: test.yml)
zsh tests/workspace.zsh
# the menu bar app: its model against fixed input, and that it builds (Mac with Command Line Tools; CI: test.yml)
zsh tests/menubar.zsh
# the network proxy: Go tests run anywhere; build-proxy writes libexec/ (git-ignored), needed by the integration tests
(cd proxy && gofmt -l . && go vet ./... && go test ./...)
scripts/build-proxy
# integration tests, real Mac only (CI: test.yml on macos-latest)
zsh tests/integration.zsh
```

`tests/integration.zsh` creates real encrypted volumes and Keychain items for the clients `ci-a`, `ci-b`, `ci-c` (the last one larger, for `airlock compact`), isolated from the user's setup via `AIRLOCK_VAULTS=~/Airlock-ci`, `AIRLOCK_MOUNTS=~/clients-ci` and `AIRLOCK_CONFIG=/dev/null`, and removes them on exit. It checks the promises of SECURITY-PLAN.md from inside the sandbox with `expect "<what>" yes|no '<shell snippet>'`; known open gaps use `xfail`. There is no way to run a single test: comment out the rest or run the snippet by hand with `zsh bin/airlock run ci-a -- /bin/sh -c '…'`. It writes to the login keychain and `~/.config/airlock/state`, so ask before running it locally.

`profile`, `help` and `version` are the only subcommands that run off macOS (see `main`). Anything else (`new`, `open`, `shell`, `run`) touches real encrypted volumes, the Keychain and password managers: never run those against the user's real clients to "test" a change. `./install.sh` symlinks `~/.local/bin/airlock` to this checkout.

## Layout and architecture

- `bin/airlock`: the whole host-side CLI (~1300 lines). Sections: config, secret stores (keychain/bw/op), mount, tool registry, workspace layout, sandbox, terminal, `cmd_*` subcommands, `main` dispatcher at the bottom. Runs with `setopt err_exit pipe_fail no_unset`, so unset variables and failing pipelines abort.
- `share/workspace.zsh`: the `airlock`/`al` function used **inside** a workspace shell (`pull`, `status`, `clone`, `note`, `time`, …). Separate from `bin/airlock`.
- `share/banner.zsh`: start banner shown in workspace shells.
- `share/bin/`: `airlock` and `claude` as programs for inside a workspace, copied to `<client>/.airlock/bin/` (first in `PATH`) on every start. `airlock` makes the in-workspace commands work without an interactive shell; `claude` starts Claude Code with the text of `airlock info` (`_al_info` in `workspace.zsh`) as an appended system prompt. Keep that text true: it is what the agent believes about the sandbox.
- `share/scan.zsh`: repository scan (F7). Used in three places: sourced inside the workspace (`al scan`, banner count), sourced by `bin/airlock` for `_al_scan_status` / `_al_scan_print`, and its collecting part `_al_scan_raw` is run by `airlock scan` **inside** the client's sandbox. Approvals live in `~/.config/airlock/state/<client>.scan`; the workspace only gets the read-only copy `.airlock/zsh/scan-approved`.
- `proxy/`: `airlock-proxy` (F6). One process per workspace session, started by `net_start` outside the sandbox; `rules.go` reads `<client>/.airlock/network` plus `share/network.defaults`, `proxy.go` decides and forwards, `main.go` has the subcommands (`serve`, `ctl` for the control socket, `connect` for ssh inside the sandbox, `check`). `relay.go` (`relay`) is a second, separate process per mounted client that offers listed Unix sockets under `<client>/.airlock/run` to sessions that are already running (`relay_start` / `relay_stop`; it listens on the volume, so `do_unmount` stops it first). The zsh side is the section "network (F6)" in `bin/airlock` (`net_mode`, `net_start`, `cmd_net`). The mode is parsed twice, in zsh (`net_mode`) and in Go (`loadRules`): keep them in step, both read anything unclear as `enforce`.
- `share/tools.conf`: tool registry (`name default kind paths`), overridable via `~/.config/airlock/tools.conf`.
- `share/completions/_airlock`: zsh completion, `get.sh` / `install.sh`: installers, `raycast/`: Raycast script commands, `menubar/`: native menu bar app in Swift (`Model.swift` parsing and titles, `main.swift` AppKit, which draws the menu bar lock in code). The logo is `docs/assets/logo.svg`; the app icon `menubar/AppIcon.icns` is rendered from `menubar/icon*.svg` by `menubar/make-icon` and committed, so every build copies the same bytes. Built by the release workflow with the Xcode in `menubar/xcode` (`menubar/build.zsh --pinned`, never in `$TMPDIR` since it runs outside the sandbox), shipped as `libexec/airlock.app`, signed and notarized like the proxy; `airlock menubar on` starts it through a LaunchAgent. It reads `airlock list --porcelain` and acts only through `airlock open/close/time`: keep the porcelain format stable.

### Start of a workspace shell (`sandbox_exec`)

1. `ensure_layout` regenerates `<client>/.airlock/` on **every** start: applies tool modes (`apply_tools`), writes `zsh/.zshrc` etc. from a heredoc, and **copies** `share/banner.zsh` and `share/workspace.zsh` into `<client>/.airlock/zsh/`. The sandbox cannot read the airlock checkout or the registry, so anything the in-sandbox code needs must be copied or snapshotted there (see `zsh/status`).
2. If control files (`tools`, `allow-read`, `secrets.env`, `network`, …) changed since the last start, airlock shows the change and asks for confirmation (`control_sums` / `control_trust`, checksums in `~/.config/airlock/state/<client>.sums`).
3. `ensure_keychain` (tool `keychain` isolated, the default): creates `<client>/.airlock/home/Library/Keychains/airlock.keychain-db` on the first start, rewrites the plist in the client home that makes it the default keychain, and unlocks it through `security -i` on stdin. `do_unmount` locks it again.
4. `net_start` (network mode other than `off`): starts `airlock-proxy` in `/` with `--parent $$` and reads port and token from its first output line. `$$` is the process that becomes the sandboxed command, so the proxy ends with the session.
5. `gen_profile` writes the Seatbelt profile: `allow default`, deny `file-read-data file-write*` under `/Users` and `/Volumes`, then allow back the shared-ro tool paths, shared-rw paths, `allow-read` extras and the client volume. After that: `.airlock/` is read-only except `home`, `claude`, `time`, `tmp`, `zsh_history`, `gitconfig` and `ssh/known_hosts`; signals only within the same sandbox; no AppleEvents; no clipboard unless the `clipboard` tool is shared; `.airlock/keychain.pw` is unreadable.
6. The command is wrapped in env (`HOME=<client>/.airlock/home`, `ZDOTDIR`, `GIT_CONFIG_GLOBAL`, `CLAUDE_CONFIG_DIR`, …), then secrets from `secrets.env` (`op run` for `op://` refs, resolved **outside** the sandbox), then outermost an `env -u` that scrubs password-manager sessions.

### Invariants to keep

- **Seatbelt operation names must match**: a rule naming a specific operation beats a wildcard regardless of order (`file-read-data` beats `file-read*`). Every `allow` that re-opens a denied path must name the same operations as the deny. The CI smoke test greps for the exact deny line.
- **Seatbelt rule order matters for network rules**: path rules on `network-outbound` (the Unix-socket block) must come before the ip rules, or the allow for the proxy port stops working. Change that block only with the macOS runner as judge.
- File rules do not cover Unix sockets: connecting is `network-outbound`, denied for every path and allowed back one by one in `gen_profile`. A socket of airlock's own that takes commands also needs a key, as the proxy's control socket has.
- Never use `mktemp` in `$TMPDIR` or `/tmp` for anything airlock reads again outside the sandbox (profiles, start lines, signer lists, downloads): every workspace can write there. Use `priv_tmp`.
- The socket relay runs outside the sandbox and must only forward to paths the client lists, never through a link, and only below the real home where no workspace can write (`relayAllowed` in `relay.go`, the folders come from `relay_where` and, per client, `rw_note`; a new writable place for workspaces must be added there): a session started before the socket was listed has no Seatbelt rule yet that keeps it from planting a link there.
- The proxy must never connect to this Mac's own addresses except on ports the client lists (`localRefused` in `proxy.go`): it runs outside the sandbox.
- `sb_path` also emits the resolved (`:A`) path when it differs, since Seatbelt matches real paths.
- A workspace must not be able to widen its own permissions: anything airlock reads **outside** the sandbox on the next start stays read-only inside it. New writable paths under `.airlock/` need a reason and a test.
- Secrets never go through argv (visible in `ps`): volume passwords reach `security` / `op` via stdin, the recovery passphrase via a file descriptor. The integration test samples `ps` to check this.
- Tool modes (`isolated` / `shared` / `shared-ro`) are realized as symlinks in the client `$HOME`. Never delete client data: an isolated path replaced by a shared one is parked as `<path>.airlock-isolated` and restored on re-isolate. Never create files through a symlinked parent (it would land in the real home); `apply_tools` checks this.
- The host never reads repo content directly (links, odd file names, git config are untrusted): run the reading inside the sandbox with `kc_run` and validate what comes back, as `scan_collect` does.
- Password-manager sessions (`OP_SERVICE_ACCOUNT_TOKEN`, `OP_SESSION_*`, `OP_CONNECT_*`, `BW_SESSION`, …) must never reach a workspace, except when set on purpose in that client's `secrets.env`. The same holds for the other credentials and interpreter hooks of the starting shell (`scrub_names`, matched by variable name; `AIRLOCK_ENV_KEEP` lists exceptions). The scrub is the outermost `env -u`, so `secrets.env` is applied after it.
- Commands needing the host (`close`, `tools`, `secret`, `update`, …) don't work inside the sandbox; `workspace.zsh` says so instead of trying.

- Keychain: the Security framework finds keychains through `$HOME`. Never name a keychain `login.keychain-db` (unlock then always reports an error), never run `security default-keychain -s` or `list-keychains -s` without `HOME=<client home>` (it would change the user's real settings), and remember that a locked or missing default keychain makes tools hang on a dialog nobody sees. `tests/spike-keychain.zsh` records how this was found; it is CI only.

## Working rules

- Work on a branch; merge to `main` fast-forward once `test.yml` is green on it.
- Every security claim gets a test first that fails, then the fix. Known gaps are `xfail` entries. Seatbelt is undocumented: don't trust a guess, let the macOS runner decide.
- Never put a real client name into the repo, commit messages or examples; examples use `acme`.
- Background processes must not hold anything on the client volume (cwd, open files): it blocks unmount.
- In tests, wrap anything that might wait for a dialog in the `T <seconds>` helper.

## When adding or changing a subcommand

- Host CLI: add `cmd_<name>` and a case in `main`; the help text is the header comment of `bin/airlock` (`usage` prints lines 2–26 with `sed`, so keep the header within that range or adjust `usage`).
- In-workspace command: `share/workspace.zsh`.
- Update `share/completions/_airlock` and the user docs (README.md, docs/usage.md or docs/network.md).
- Sandbox or isolation changes: add an `expect` line to `tests/integration.zsh`.
- New config variables: default them near the top of `bin/airlock` (`: ${VAR:=...}`) and document them in `config.example`. Values needed inside the sandbox must be passed through the `env` list in `sandbox_exec`.

## Releasing

Bump `AIRLOCK_VERSION` in `bin/airlock`, commit, push `main`, then run `scripts/release` (don't tag by hand). It tags, waits for CI to publish a **pre-release** (the workflow fails if the tag does not match `AIRLOCK_VERSION`), checks that the package is identical to the tagged commit, signs it with the maintainer's SSH key via the 1Password agent (Touch ID), uploads `airlock.tar.gz.sig` and only then marks it latest. Before signing it also rebuilds `airlock-proxy` from the tag and compares the bytes, so it needs Go, and rebuilds the menu bar app with the Xcode named in `menubar/xcode` (installed as any `/Applications/Xcode*.app`) and compares its code; the compiler is pinned by the `toolchain` line in `proxy/go.mod` (bump it on purpose, never as a side effect). With `share/codesign-team` present (an Apple team ID), the `sign` job of `release.yml` signs the proxy with that team's Developer ID certificate from the repository secrets and has it notarized; `scripts/release` then compares code directory hashes instead of bytes (`proxy_signed`). Signing needs the user at the keyboard: don't run `scripts/release` on your own.

The public key lives in two places that must agree: `share/release-key.pub` and `RELEASE_KEY=` in `get.sh`; `scripts/set-release-key` updates both. `get.sh` and `airlock update` refuse unsigned or wrongly signed packages (`airlock verify <package> <sig>` checks one by hand). Releases also carry a build-provenance attestation.

Commit messages use conventional prefixes (`feat:`, `fix:`, `docs:`, `chore:`).
