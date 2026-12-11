# airlock security plan

Status: step 1 is implemented (0.8.0); steps 2 to 5 are planned.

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
| F6 | No network control at all. | 3 |
| F7 | **Reported since step 3 (`airlock scan`), not blocked.** A cloned repository can bring Claude hooks, MCP servers, `.envrc`, git hooks and install scripts that run without review. | 2, 3 |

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

Verified by `tests/scan.zsh` (47 checks, no sandbox needed) and `tests/integration.zsh` (11 checks for the parts that need the sandbox).

Not covered: files ignored by git below the top of a repo; `Makefile` targets called from hooks (the hook itself is reported); other package managers' install scripts (`setup.py`, `build.rs`, `Gemfile`); settings a workspace writes into its own home (`.airlock/home`, `.airlock/gitconfig`), which are the client's own space.

### Step 4: network proxy (F6)

**Component.** `airlock-proxy`, a small Go binary (CONNECT and plain HTTP, no TLS interception), built and attested in CI, started by airlock outside the sandbox, one instance per workspace session on `127.0.0.1:<random port>` with a per-session token.

**Sandbox side.** `HTTPS_PROXY`/`HTTP_PROXY`/`ALL_PROXY` set; Seatbelt denies all outbound network except the proxy port (and, per client, localhost for dev servers); the DNS service is denied so names cannot be used as a side channel; the SSH wrapper gets a `ProxyCommand` through the proxy, limited to allowlisted hosts on port 22.

**Modes per client** (`airlock net <client> mode …`):

| Mode | Unknown host | Use |
|---|---|---|
| `log` | allowed, recorded | first days with a new client: collect what is really used |
| `ask` | connection held, you decide: allow once / allow always / deny | building the allowlist |
| `enforce` | denied, recorded | normal operation once the list is good |

**Where you decide.** The decision must come from outside the sandbox, otherwise the agent approves itself, and it cannot appear inside the workspace terminal, where a Claude session or another full-screen program is running. Two front ends for the same pending queue:

- `airlock net <client> watch`: a terminal view (opened automatically as a second tab by `airlock open` in `ask` mode) listing pending and recent requests; `a` allow always, `o` once, `d` deny.
- a macOS dialog with the same three buttons when no watch view is open.

A held connection times out after 30 s as denied. Inside the workspace, `al net` only shows the list and what was blocked.

**Commands.** `airlock net <client> list | allow <host> | deny <host> | log | mode <log|ask|enforce>`; `airlock net <client> learn` turns the recorded hosts of `log` mode into a proposed allowlist to confirm line by line. Defaults for all clients (GitHub, Anthropic API, package registries) live in the global config and can be removed per client.

**Storage.** `<client>/.airlock/network`, read-only inside the sandbox (step 1).

**Limits, stated plainly.** A host allowlist does not stop data leaving through an allowed host (a gist on github.com, a prompt to the Anthropic API). Wildcards (`*.amazonaws.com`) widen that. Tools that ignore proxy variables stop working until they are configured.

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
- Proxy as a small signed Go binary, with `log`, `ask` and `enforce` modes.
- Clipboard switchable per client, isolated by default.

## Open decisions

1. Signing of `airlock-proxy`: Developer ID and notarization (needs an Apple Developer account) or ad-hoc signature plus GitHub attestation.
2. Localhost: may a workspace reach any local port by default (dev servers), or only ports it lists.
