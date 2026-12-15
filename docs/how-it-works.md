# How airlock works

What a workspace can and cannot do, the layers that make it so, and the limits. The threat model and the open findings are in [SECURITY-PLAN.md](SECURITY-PLAN.md). Back to the [README](../README.md).

**Contents:** [What a workspace cannot do](#what-a-workspace-cannot-do) · [Layers](#layers) · [Layout of a client volume](#layout-of-a-client-volume) · [Limits](#limits)

## What a workspace cannot do

Tested on macOS in CI (`tests/integration.zsh`).

- read or write your real home, `~/.ssh`, other clients' volumes
- change its own airlock settings (`.airlock/tools`, `allow-read`, `secrets.env`): they are read-only inside, and if they changed outside airlock asks before the next start
- signal processes outside the sandbox, send AppleEvents to other apps
- read the clipboard, unless you run `airlock share <client> clipboard`
- inherit the credentials of the shell you start it from: `GH_TOKEN`, `AWS_*`, `KUBECONFIG`, `DATABASE_URL` and every variable named like `*TOKEN*`, `*SECRET*`, `*PASSWORD*`, `*AUTH*`, `*API_KEY*` or `*_KEY` (in any case) are removed, and so are addresses with a user, token or password in them (`https://token@…`, `…?access_token=…`), interpreter hooks and search paths (`NODE_OPTIONS`, `PYTHONPATH`, `BASH_ENV`, `DYLD_*`, …) and git helpers (`GIT_ASKPASS`, `GIT_CONFIG_*`, …). This goes by name: a secret in a variable with a harmless name still gets through. What a client needs goes into its `secrets.env`; `airlock env` inside lists the names that were removed; `AIRLOCK_ENV_KEEP+=(NAME)` in the config makes an exception. Variables that your own `.zshrc` exports are set again when the shell inside reads it, unless you isolate `zsh`
- open your login keychain: each workspace has its own keychain inside its volume (see [keychain per client](usage.md#keychain-per-client))
- connect to a Unix socket outside its volume: Docker, password-manager, gpg and ssh agents, a tmux server or a database that runs outside. Sharing a tool opens that tool's sockets; `airlock net <client> socket <path>` opens a single one
- approve the files the [repository scan](usage.md#repository-scan) reports: approvals are kept outside the workspace
- with a [network mode](network.md) set: connect anywhere except through airlock's proxy, look up names, reach local ports you did not list, hand a URL to your browser with `open`, or change its own list of hosts

Without a network mode (the default for now) the network is open.

## Layers

| Layer | What | Mechanism |
|---|---|---|
| Data at rest | one APFS volume per client | `hdiutil` encrypted sparsebundle in `~/Airlock/`, mounted at `~/clients/<client>` |
| Volume key | random 264-bit password | macOS Keychain (default) or 1Password (`AIRLOCK_SECRETS=op`), see [backup](backup.md) |
| Filesystem view | only the client volume (rw) plus toolchains/dotfiles (ro) | Seatbelt profile via `sandbox-exec`, generated per client (`airlock profile acme`) |
| Claude Code | own login, settings, MCP, history | `CLAUDE_CONFIG_DIR=<client>/.airlock/claude` |
| Git | own identity | `GIT_CONFIG_GLOBAL=<client>/.airlock/gitconfig` (includes your `~/.gitconfig`) |
| SSH | own key, config, known_hosts; no agent | `<client>/.airlock/ssh/`, `ssh`/`scp`/`sftp` shims and `GIT_SSH_COMMAND` use `-F` on it; `~/.ssh` and `SSH_AUTH_SOCK` are not visible |
| Keychain | own keychain per client, your login keychain is out of reach | `<client>/.airlock/home/Library/Keychains/airlock.keychain-db`, unlocked by airlock before the start, locked on close |
| Secrets | env vars per client | `<client>/.airlock/secrets.env`, `op://` references resolved by `op run` **outside** the sandbox |
| Tool configs | everything tools write to `~` (gh, aws, ngrok, docker, kube, npm, caches) | own `$HOME=<client>/.airlock/home`; your toolchains and dotfiles are mirrored in as read-only symlinks |
| History | shell history | `<client>/.airlock/zsh_history` |
| Network (opt-in) | only listed hosts | `airlock-proxy` outside the sandbox, see [network control](network.md) |

## Layout of a client volume

```
~/clients/acme/
  README.md
  repos/
  .airlock/
    secrets.env     KEY=value or KEY=op://Vault/Item/field
    gitconfig       [user] for this client
    ssh/            id_ed25519, config, known_hosts (airlock key <client>)
    keychain.pw     password of the client's keychain (not readable inside)
    allow-read      extra read-only paths, one per line
    claude/         CLAUDE_CONFIG_DIR
    zsh/            ZDOTDIR, sources your normal rc files
    home/           the client's $HOME: ~/.config/gh, ~/.aws, ngrok, ~/.docker, ...
    bin/            ssh/scp/sftp wrappers
```

## Limits

- **The network is open until you set a network mode** (`airlock net <client> mode log`, see [network control](network.md)). Until then code in the sandbox can send whatever it can read in the client volume anywhere.
- **Other Mach services stay reachable.** The profile still allows everything by default; a strict profile is step 5 of the [security plan](SECURITY-PLAN.md). Unix sockets outside the client volume are not reachable from inside (1Password, Docker, tmux), unless the tool is shared or the socket is listed. A database you run on your Mac with a socket in `/tmp` needs `airlock net <client> socket <path>`; tmux inside a workspace gets its socket in the volume (`TMUX_TMPDIR`). With `chrome` shared, the bridge socket of Claude in Chrome is reachable, nothing else in the temp directories.
- **Apps with their own keychain access group** (signed apps using the data protection keychain) do not use the per-client keychain file. Command-line tools do.
- **Claude Code's own sandbox will not start inside airlock** (macOS does not nest Seatbelt). Claude falls back to running unsandboxed inside the airlock sandbox, which is the point.
- **Toolchains in your real home are read-only.** Claude's auto-updater is switched off inside (`DISABLE_AUTOUPDATER=1`); run `claude update` outside. `nvm install`, `rustup update` etc. do not work inside airlock. Update tools outside.
- `sandbox-exec` is marked deprecated by Apple but is what Claude Code, Chrome and others build on.
