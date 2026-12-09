# airlock roadmap

Features worth adopting from related projects, sorted into releases. Each item names where the idea comes from.

Related projects reviewed (December 2026):

| Project | What it does | What airlock lacks that it has |
|---|---|---|
| [tentaqles (`tq`)](https://github.com/tentaqles/tentaqles) | One identity per client folder, activated on `cd`: git identity, per-CLI login dirs, Claude config, browser profile, Claude Code guard hook. Not a sandbox. | Guard hook, browser profile, PATH scoping, setup wizard, client language for Claude, provenance-verified installer |
| [oUI](https://github.com/Ferez22/oui) | Terminal multiplexer with profiles: own `$HOME` and **own macOS keychain** per profile. Not a sandbox. | Per-client keychain, saved tab/split layouts, "which tools are logged in" panel, token env scrubbing |
| [ora](https://github.com/rithyhuot/ora) | Per-invocation Seatbelt sandbox for AI CLIs with a loopback CONNECT proxy and domain allowlist. | Network allowlist, protected `.git/hooks` and `.envrc`, env scrubbing of interpreter hooks, deny events in real time |
| [ai-jail](https://github.com/akitaonrails/ai-jail) | Sandbox wrapper (bwrap / Seatbelt) for AI agents with private home mode. | Audit log, `.git` metadata protection, masked project secrets, phantom credentials |

None of them combines per-client identity, an OS sandbox, encrypted per-client volumes, auto-lock and time tracking. That combination stays airlock's core.

---

## 0.7: quick wins (small, mostly hardening)

- [ ] **macOS integration tests in CI** (own backlog). `macos-latest` runner: create a volume, mount, run commands in the sandbox, assert that `~/.ssh` and other clients are denied and the workspace is writable. Would have caught the `file-read-data` vs `file-read*` bug.
- [ ] **Scrub inherited secrets** (oUI, ora). Before the sandbox starts, unset token variables from the outer shell (`GH_TOKEN`, `GITHUB_TOKEN`, `AWS_*`, `NPM_TOKEN`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `KUBECONFIG`, `VAULT_TOKEN`, `DATABASE_URL`, …) and interpreter hooks (`DYLD_*`, `NODE_OPTIONS`, `PYTHONSTARTUP`, `BASH_ENV`, `RUBYOPT`, `PERL5OPT`, `JAVA_TOOL_OPTIONS`). Only `secrets.env` puts tokens back in.
- [ ] **Protect `.git/hooks`, `.git/config` and `.envrc`** (ora, ai-jail). Seatbelt deny on writes via path regex under `repos/`, so code inside the sandbox cannot plant a hook or a direnv file that runs on the next `cd`. Opt-out per client for maintenance.
- [ ] **`airlock denials <client>`** (ora `--verbose`, ai-jail audit log). Shows Seatbelt deny events of the client's processes from the unified log (`log show --predicate 'sender == "Sandbox"'`), with a hint which tool or `allow-read` entry would fix it. Turns yesterday's manual debugging into one command.
- [ ] **`airlock accounts <client>`** (oUI side panel). Login status per tool: `gh auth status`, `aws sts get-caller-identity`, Claude account, ngrok config, SSH key registered. Also shown compactly in the banner.
- [ ] **Warn outside airlock** (tentaqles: "the folder decides"). Optional hook for the normal `~/.zshrc`: entering `~/clients/<x>` without being in its airlock shell prints a one-line warning with `airlock open <x>`.
- [ ] **Signed provenance for releases** (tentaqles installer). `actions/attest-build-provenance` in the release job; `get.sh` runs `gh attestation verify` when `gh` is logged in, on top of the SHA-256 check.

## 0.8: identity

- [ ] **Own keychain per client** (oUI). The biggest remaining gap: Claude Code and `gh` store logins in the shared login keychain. Plan: a `login.keychain-db` inside the client volume under the client `$HOME` (`Library/Keychains`), password generated and stored in the real login keychain (or 1Password), unlocked by airlock before the shell starts. First a spike: confirm that the Security framework resolves the default keychain through `$HOME` (oUI's approach suggests it does), then make `keychain` a tool mode (`isolated` by default).
- [ ] **Browser profile per client** (tentaqles). `BROWSER` in the sandbox points to a small launcher that opens links in the client's Chrome profile (`--profile-directory`). Makes `gh auth login`, `aws sso login` and `claude login` land in the right browser session.
- [ ] **Tool mode `off`** (tentaqles PATH scoping). Tools a client does not use are replaced by a shim that prints "not used in this workspace" instead of running with the wrong account.
- [ ] **Interactive `airlock new`** (tentaqles `reach`). Asks git name/email, git host, clouds, CLIs, language; shows what it will create and writes only after `yes`. Sets tool modes accordingly.
- [ ] **Templates and client language for Claude** (tentaqles, own backlog). `airlock new acme --from default`; the template carries tool modes, `allow-read`, Claude settings and a `CLAUDE.md` with the client's language and conventions.

## 0.9: workflow

- [ ] **Claude Code identity guard** (tentaqles hook). A `PreToolUse` hook in each client's Claude config blocks `git commit/push`, `gh` and cloud CLIs when git email, `gh` user or AWS account do not match the client's configured identity. Also blocks commands that address another client's mount path.
- [ ] **Saved layouts** (oUI workspaces). `.airlock/layout.toml` with tabs and splits and the command each starts (e.g. `claude`, dev server, logs); `airlock open acme` restores it in Ghostty or iTerm.
- [ ] **Offboarding** (own backlog, tentaqles `drop`). `airlock archive` exports the encrypted volume, lists tokens to revoke at the client, then removes workspace and keychain item after confirmation.
- [ ] **Homebrew tap** (tentaqles, own backlog). `brew install 8upio/tap/airlock`, updated by the release job.

## 1.0: network

- [ ] **Domain allowlist per client** (ora, sandbox-runtime). Loopback CONNECT proxy started by airlock outside the sandbox; Seatbelt allows outbound only to that proxy; `HTTPS_PROXY`/`HTTP_PROXY` set inside. Allowlist per client in `.airlock/network` plus defaults (GitHub, Anthropic, package registries). `airlock denials` also lists blocked hosts.
- [ ] **Restrict Mach services** (ora known gap). Narrow `mach-lookup` so the sandbox cannot reach the keychain of other clients or password-manager XPC services. Depends on the per-client keychain.
- [ ] **Phantom credentials** (ai-jail), optional. Real API keys stay outside; the proxy swaps a placeholder for the real value only towards the bound host.

## Not planned

- Auto-activation on `cd` (tentaqles). airlock deliberately opens a separate sandboxed shell; a plain `cd` cannot apply a sandbox to the running shell.
- Masking project files such as `.env` (ai-jail). Inside a client volume everything belongs to that client; the threat is other clients and your own data, not the client's files.
- Own terminal multiplexer (oUI). Layouts reuse Ghostty or iTerm instead.
