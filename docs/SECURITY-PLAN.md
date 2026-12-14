# airlock security plan

Status: steps 1 to 4 are released in 1.0.0, the first release since 0.7.3 (the version numbers 0.8.0 and 0.9.0 below were development versions and never published); step 5 is planned.

## Threat model

airlock defends against **code running inside a client workspace**: a malicious or compromised repository, a dependency's install script, or an AI agent that was misled by what it read. That code must not

1. read or change anything of another client or of your own home,
2. obtain credentials that were not given to this workspace,
3. send the client's data to places you did not approve,
4. widen its own permissions for the next session.

Not in scope: malware that already runs outside airlock with your user's rights, and attackers with physical access to an unlocked Mac (auto-lock narrows that window).

## Findings in the current design (0.7.x)

Suspected from reading the code; each needs a test on a Mac before and after the fix.

| # | Finding | Goal violated |
|---|---|---|
| F1 | The workspace can write its own control files: `.airlock/tools`, `allow-read`, `secrets.env`. airlock reads them outside the sandbox on the next start. An agent can add `.ssh` to `allow-read`, switch `aws` to `shared`, or add `X=op://Private/<any item>/password` to `secrets.env`, which `op run` then resolves with your login. | 2, 4 |
| F2 | **Confirmed by test, fixed in 0.9.0.** Volume passwords are created by the `security` tool, so `security find-generic-password -s airlock -a <any client> -w` returns them without a prompt. The sandbox can read the login keychain file and reach the keychain service. | 2 |
| F3 | Volume passwords appear in process arguments (`security add-generic-password -w <pw>`, `op item create password=<pw>`), visible to every local process, including sandboxed ones, via `ps`. | 2 |
| F4 | All workspaces share `/tmp` and `$TMPDIR`. | 1 |
| F5 | The profile is `(allow default)`: clipboard, AppleEvents, signals to other processes, all Mach services and all network access are open. | 2, 3 |
| F6 | **Closed per client since step 4, once a network mode is set (`airlock net`).** No network control at all. | 3 |
| F7 | **Reported since step 3 (`airlock scan`), not blocked.** A cloned repository can bring Claude hooks, MCP servers, `.envrc`, git hooks and install scripts that run without review. | 2, 3 |
| F8 | **Found by test during step 4, fixed there.** Connecting to a Unix socket is a network operation, which the file rules do not cover: a workspace could reach every socket of your session: Docker, password-manager and gpg agents in your home, the ssh-agent under `/var/run` even with `ssh` isolated, a tmux server in `/tmp` (a shell outside the sandbox). | 1, 2 |
| F9 | **Found by review during step 4, fixed there.** airlock wrote the Seatbelt profile of a session, the proxy's start line, the list of release signers and downloaded updates into `$TMPDIR`, where every workspace can write (F4). A workspace that wins the race replaces the profile of the next session. | 1, 4 |

## Plan

### Step 1: close the cheap holes (done in 0.8.0)

Verified by `tests/integration.zsh` on a GitHub macOS runner (39 checks).

- **Control files read-only inside the sandbox (F1): done.** `.airlock/` is write-denied except `home/`, `claude/`, `time/`, `tmp/`, `zsh_history`, `gitconfig` and `ssh/known_hosts`. When `tools`, `allow-read`, `secrets.env` or `network` changed since the last start and airlock did not change them, airlock shows what they now contain (for `secrets.env`: variable names and 1Password references, never values) and asks before starting; without a terminal it refuses.
- **No passwords in arguments (F3): done for the keychain** (`security -i`, verified by sampling the process list during `airlock new`) and the recovery file (`-pass fd:`). The 1Password path now sends a JSON template on stdin but has **not been run against a real account yet**. Bitwarden already used stdin.
- **Own temp directory per client (F4): partly.** `TMPDIR` points into the volume (unless the workspace shares `chrome`, whose bridge socket lives in the real one). `/tmp` itself is still shared; closing that is part of step 5.
- **Targeted denies (part of F5): done** for signals to processes outside the sandbox, AppleEvents, and the clipboard (tool `clipboard`, isolated by default, `airlock share <client> clipboard`). The clipboard check is skipped on machines without a pasteboard, so confirm it once on a real Mac. Not done: hiding other processes from `ps` (moved to step 5).
- **Dropped: write protection for `.git/hooks` and `.git/config`.** In airlock the whole terminal, including your own `git`, runs inside the sandbox, so a planted hook runs with the same rights the agent already has, and denying `.git/config` breaks ordinary git commands. The repository scan in step 3 reports hooks instead.
- **CI: done.** Integration tests on macOS for every push; build provenance attestations for release assets, checked by `get.sh` when `gh` is available.

Found on the way and fixed: a background process of the time tracking kept the volume busy, so `airlock close` could fail for up to a minute after leaving a shell; client volumes are no longer indexed by Spotlight.

### Step 2: keychain per client (F2) (done in 0.9.0)

Verified by `tests/integration.zsh` on a GitHub macOS runner (60 checks, 16 of them for the keychain). The spike (`tests/spike-keychain.zsh`, three rounds on macOS 26.7) answered how the Security framework finds keychains:

- It goes through `$HOME`. The default keychain and the search list come from `$HOME/Library/Preferences/com.apple.security.plist`; with the client home as `$HOME` your real settings are never read or written.
- A keychain named `login.keychain-db` in the client home would be the default without a plist, but `unlock-keychain` on it always reports `errSecAuthFailed` although it unlocks (login keychain special case, possibly a check against the account password). The client keychain is therefore `airlock.keychain-db`, named in a plist that airlock writes on every start.
- A locked keychain makes `security` (and every tool using it) wait for a dialog. With `keychain` isolated and no keychain at all, writing hangs the same way. So the keychain must exist and be unlocked before the shell starts.
- `securityd` keeps a keychain unlocked across unmount and remount. airlock locks it on close.

What was built:

- **Tool `keychain`, isolated by default.** The symlink to `~/Library/Keychains` and its Seatbelt allow rules are gone; the workspace cannot read the login keychain file (default keychain, by path, `dump-keychain`). F2 is closed by absence: volume passwords stay where they were, the workspace just cannot get there.
- **Own keychain per client** in the volume, created on the first start, unlocked before every start, locked on close. Password: random, in `.airlock/keychain.pw`, passed to `security -i` on stdin (never in arguments), read-denied inside the sandbox.
- `gh`, Claude Code and other command-line tools store their tokens there. One login per workspace is needed after the update.
- `airlock share <client> keychain` restores the old behaviour for one client, with a warning.

Not covered: apps that use the data protection keychain through an access group (signed apps, not command-line tools) talk to `securityd` directly. Narrowing Mach services is part of step 5.

Confirmed on a real Mac: a session with Claude Code and `gh` inside a workspace (login, `airlock close`, reopen) keeps `gh` signed in, and no keychain dialog appears.

### Step 3: repository scan (F7) (done, not released yet)

- `al scan`, run automatically after `al clone` and summarized in the banner.
- Reports: `.claude/settings*.json` (hooks, permissions, `env`, `apiKeyHelper`, status line), `.mcp.json`, `CLAUDE.md`/`AGENTS.md` (presence only), `.envrc`, non-sample files in `.git/hooks`, `core.hooksPath` and the hooks there, `.vscode/tasks.json`, lifecycle scripts in `package.json`.
- Approvals: `airlock scan <client> approve [repo...]` in a normal terminal records a hash per file in `~/.config/airlock/state/<client>.scan`. The workspace gets a read-only copy (`.airlock/zsh/scan-approved`), so `al scan` can tell new, changed and approved apart but cannot approve.
- The host never reads repo files itself: the collecting part runs inside the client's sandbox and the host checks every line of its output (real sha256 or not approvable, control characters removed). A link inside its repo is compared by the content behind it; a link that points out of the repo is never read and can never be approved. `core.hooksPath` comes from git itself (included files and the client's global gitconfig count), `package.json` scripts are read as JSON, and where that reading is not certain the whole file is compared.
- This is a warning layer. The containment is the sandbox and the proxy.

Verified by `tests/scan.zsh` (50 checks, no sandbox needed) and `tests/integration.zsh` (11 checks for the parts that need the sandbox).

Not covered: files ignored by git below the top of a repo; `Makefile` targets called from hooks (the hook itself is reported); other package managers' install scripts (`setup.py`, `build.rs`, `Gemfile`); settings a workspace writes into its own home (`.airlock/home`, `.airlock/gitconfig`), which are the client's own space.

### Step 4: network proxy (F6) (done, not released yet)

Off by default for now: a client gets it with `airlock net <client> mode log|ask|enforce`, or all clients with `AIRLOCK_NET` in the config. It becomes the default once it has run on real workspaces for a while, the same way step 5 is planned.

**Component.** `airlock-proxy` (`proxy/`, Go, standard library only): CONNECT and plain HTTP, no TLS interception. airlock starts one per workspace session, outside the sandbox, on a random port of `127.0.0.1`, and the proxy ends when the session's process is gone. It runs in `/` and opens the log only for the moment of writing, so it never blocks unmount. It prints port and session token on its standard output; the token is exported into the session's environment and appears in no argument list.

**Sandbox side.** The profile denies name lookups (the mDNSResponder socket) and all outbound IP connections, then allows `localhost:<proxy port>` and the local ports the client lists. The order of these rules matters: with the path rule after the ip rules, the allow for the proxy port stopped working (found by trying). `HTTPS_PROXY`, `HTTP_PROXY`, `ALL_PROXY` (both spellings), `NO_PROXY` for localhost and `NODE_USE_ENV_PROXY=1` are set. `ssh`, `scp`, `sftp` and `GIT_SSH_COMMAND` are wrappers that add a `ProxyCommand` through a copy of the proxy binary in `.airlock/bin` (read-only inside), so ssh does not resolve names itself.

**Modes per client** (`airlock net <client> mode …`):

| Mode | Unknown host | Use |
|---|---|---|
| `off` | no proxy, network open | default for now |
| `log` | allowed, recorded | first days with a new client: collect what is really used |
| `ask` | connection held, you decide: always / this session / deny | building the list |
| `enforce` | denied, recorded | normal operation once the list is good |

A mode that is missing where one is expected, or misspelled, is read as `enforce`. Broken lines in the list are ignored and can never widen it. `deny` lines win over every `allow`, including the defaults.

**Where you decide.** Outside the sandbox, never in the workspace terminal. The proxy holds the connection (30 s, then denied) and offers the question on a control socket in `~/.config/airlock/state/`. Two front ends: `airlock net <client> watch` (opened as a second window by `airlock open` in mode `ask`), and a macOS dialog when no watch view is polling. "Always" is stored by the proxy calling `airlock net <client> allow`, so the list has one writer. Connections to the same target share one question; an answer holds for the session.

**The control socket.** Whoever reaches it answers the questions. Two locks: the profile keeps workspaces away from Unix sockets under `/Users` (F8), and every request must carry a key from a file next to the socket that no sandbox can read.

**This Mac through the proxy.** The proxy runs outside the sandbox and would otherwise be a way to every local service. It checks the address a connection really goes to, after name resolution: link-local, multicast and unspecified addresses never; loopback and the addresses of this Mac's own interfaces only on a port listed with `airlock net <client> port`, the same ports the profile opens directly.

**Commands.** `airlock net <client> [list] | mode | allow | deny | remove | port [remove] | log | learn | watch`. Defaults for all clients (GitHub, Claude, package registries) live in `share/network.defaults`, overridable in `~/.config/airlock/network.defaults`, removable per client with a `deny` line. Inside, `al net` shows the list and what was refused.

**Storage.** `<client>/.airlock/network` (the list) and `.airlock/net.log` (what passed and what was refused; host names are client data, so the log stays in the encrypted volume). The proxy keeps the log small: at 4 MB it becomes `net.log.1` and replaces the one before. Both read-only inside the sandbox. A list changed without airlock is shown and must be confirmed at the next start (step 1).

**Sockets for running sessions.** A profile cannot change after a process started, so a listed socket is also offered under `<client>/.airlock/run/` by a relay outside the sandbox (read-only for the workspace, connectable). The relay forwards to the listed path only if no link is on the way and the path lies below the real home where no workspace can write (not the client volumes, not a tool folder this client shares read-write), compared without case, and checks that again for every connection. Where a workspace cannot write, nothing can be swapped between that check and the connect.

**F8, fixed on the way, in every mode.** `(deny network-outbound (subpath "/"))` closes all Unix sockets. Allowed back: the client volume, the paths of shared tools, the system log, the ssh-agent while `ssh` is shared, the bridge socket of Claude in Chrome while `chrome` is shared (by name; not yet tried on a real Mac), single sockets listed with `airlock net <client> socket <path>`, and the name-lookup socket while the network mode is `off`. Listed paths are never resolved through the file system: `/tmp` is writable for every workspace, and a planted link must not turn a listed socket into another one. For the same reason the workspace cannot create, replace or remove a name that is allowed outside its volume (a hard link to another socket would do), nor any folder on the way to it. `TMUX_TMPDIR` points into the volume.

**F9, fixed on the way.** Those files now live in `~/.config/airlock/state/run` (`priv_tmp`), which no sandbox can read or write; `get.sh` unpacks under `~/.cache/airlock`.

**Other programs as a way out.** `open <url>` hands an address to the browser outside. In a network mode the profile denies the LaunchServices and URL-session services (`com.apple.coreservices.launchservicesd`, `com.apple.lsd.*`, `com.apple.nsurlsessiond`). This is a list of known doors, not a closed wall: the wall is step 5.

**Distribution.** The package carries the binary for arm64 and amd64, built in the release workflow with a pinned Go toolchain and fixed flags. `scripts/release` builds it again from the tagged source and refuses to sign unless the bytes are identical, so the release signature covers a binary that provably comes from the source. No Developer ID is needed: the package is fetched with curl (no quarantine flag) and the linker's ad-hoc signature is enough to run.

Verified by `go test` in `proxy/` (list and modes, token, CONNECT and HTTP, ask queue, control socket key, local addresses, log file not followed through a link) and by `tests/integration.zsh` on a GitHub macOS runner (37 checks for the parts that need the sandbox, plus 15 for Unix sockets, name lookup and temp files).

**Limits, stated plainly.** A host allowlist does not stop data leaving through an allowed host (a gist on github.com, a prompt to the Anthropic API). Wildcards (`*.amazonaws.com`) widen that. Tools that ignore proxy variables stop working until they are configured. Not covered: Mach services other than the three named above (step 5); an upstream proxy of your own; the watch view and the dialog have not been used on a real Mac yet, only their queue is tested.

### Step 5: deny by default

- New profile mode `strict`: `(deny default)` with explicit allows for the client volume, system libraries and frameworks, the shared tools, the proxy port and a minimal set of Mach services.
- Built against the test suite from step 1, on every macOS version GitHub offers, because Seatbelt profiles are undocumented and break with OS updates.
- Opt-in per client first (`airlock tools <client> sandbox strict`), default once it has run for a while without regressions.
- Last on purpose: steps 2 and 4 remove the keychain and the network from what it has to allow.

### Afterwards

- External review of profile, proxy and installer once step 5 is default.
- Per-client Chrome profile, so Claude in Chrome does not drive the browser that holds other clients' sessions.

## Decided

- Threat model as above; the proxy's limits are accepted.
- Proxy as a small Go binary inside the signed package, with `log`, `ask` and `enforce` modes.
- Clipboard switchable per client, isolated by default.

## Decided during step 4 (say so if you want it differently)

1. Signing of `airlock-proxy`: no Developer ID. The binary is part of the SSH-signed package and is rebuilt and compared before signing. A Developer ID only becomes necessary if the binary is ever distributed on its own or through a browser download.
2. Localhost: closed, except ports the client lists (`airlock net <client> port <n>`). Open localhost would let one client's code reach another client's dev database.
3. Network control is opt-in per client until it has proven itself on real workspaces.
