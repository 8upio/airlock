# airlock security plan

Status: plan under discussion (December 2026). Nothing in here is implemented unless marked done.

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
| F2 | Volume passwords are created by the `security` tool, so `security find-generic-password -s airlock -a <any client> -w` likely returns them without a prompt. The sandbox can read the login keychain file and reach the keychain service. | 2 |
| F3 | Volume passwords appear in process arguments (`security add-generic-password -w <pw>`, `op item create password=<pw>`), visible to every local process, including sandboxed ones, via `ps`. | 2 |
| F4 | All workspaces share `/tmp` and `$TMPDIR`. | 1 |
| F5 | The profile is `(allow default)`: clipboard, AppleEvents, signals to other processes, all Mach services and all network access are open. | 2, 3 |
| F6 | No network control at all. | 3 |
| F7 | A cloned repository can bring Claude hooks, MCP servers, `.envrc`, git hooks and install scripts that run without review. | 2, 3 |

## Plan

### Step 1: close the cheap holes

- **Control files read-only inside the sandbox (F1).** Seatbelt write-deny for `.airlock/` except the parts a workspace must write: `home/`, `claude/`, `time/`, `zsh_history`, `ssh/known_hosts`. `tools`, `allow-read`, `secrets.env`, `network`, `zsh/`, `bin/` and `ssh/config` are changed only by `airlock` commands outside. airlock additionally shows a diff and asks when `secrets.env`, `tools` or `allow-read` changed since the last start (hash kept outside the volume).
- **No passwords in arguments (F3).** `security -i` with the command on stdin; `op item create` from a JSON template on stdin; recovery export with `-pass fd:` instead of an environment variable. Bitwarden already goes through stdin.
- **Own temp directory per client (F4).** `TMPDIR` inside the volume; `/tmp` and `/var/folders` of others denied.
- **Targeted denies in the current profile (part of F5).** Clipboard (`com.apple.pasteboard.1`), AppleEvents, signals and process info for processes outside the sandbox, writes to `.git/hooks` and `.git/config`. Clipboard is a tool mode (`clipboard`: isolated by default, shareable per client); `al key` then hands the copy to the outside.
- **CI.** Integration tests on a macOS runner that create a volume, start the sandbox and assert every line of the threat model (each finding above becomes a test that fails first). Build provenance attestations for release assets. ShellCheck does not support zsh, so it only covers POSIX snippets; `zsh -n` stays.

### Step 2: keychain per client (F2)

- Spike first: does the Security framework resolve the default keychain through `$HOME`? (The login through the symlinked `Library/Keychains` suggests yes.)
- If yes: `security create-keychain` at `<client home>/Library/Keychains/login.keychain-db`, random password kept in the volume, unlocked before the shell starts. The symlink to the real login keychain and its Seatbelt allow rules go away; `keychain` becomes a tool mode, isolated by default.
- `gh`, Claude Code and others then store their tokens in the client's keychain inside the encrypted volume.
- Volume passwords get an access group the sandbox cannot use: after this step the workspace cannot open the real login keychain at all, so F2 is closed by absence.
- If the spike fails: fall back to per-tool file storage (`gh --insecure-storage`, API keys via `secrets.env`) and deny the keychain service in the sandbox.

### Step 3: repository scan (F7)

- `al scan`, run automatically after `al clone` and summarized in the banner.
- Reports: `.claude/settings*.json` (hooks, permissions), `.mcp.json`, `CLAUDE.md`/`AGENTS.md` (presence only), `.envrc`, non-sample files in `.git/hooks`, `.vscode/tasks.json`, lifecycle scripts in `package.json`, `Makefile` targets run by hooks.
- Trust on first use: approved files are recorded by hash outside the sandbox; a change shows up as "changed since you approved it".
- This is a warning layer. The containment is the sandbox and the proxy.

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
