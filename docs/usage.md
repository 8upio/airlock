# Using airlock

Day-to-day work with airlock: installing and updating, the commands inside a workspace, per-client logins and tools, the repository scan and the config. Back to the [README](../README.md).

**Contents:** [Install and update](#install-and-update) · [Setting up a client](#setting-up-a-client) · [Working in a workspace](#working-in-a-workspace) · [Logins, tools and secrets per client](#logins-tools-and-secrets-per-client) · [Repository scan](#repository-scan) · [Config](#config)

## Install and update

```
curl -fsSL https://github.com/8upio/airlock/releases/latest/download/get.sh | zsh
airlock doctor
```

Installs the latest release to `~/.local/share/airlock/<version>`, links `~/.local/bin/airlock` and copies an example config to `~/.config/airlock/config` if there is none. Run the same line again to update. A specific version: `AIRLOCK_VERSION=v1.0.0` in front of `zsh`. The download is checked against the release's SHA-256.

From a checkout instead (for hacking on airlock): `git clone git@github.com:8upio/airlock.git && airlock/install.sh`. With Go installed this also builds `airlock-proxy`, which only [network control](network.md) needs.

### Signed releases

Every release package is signed with an SSH key (Ed25519) that only the maintainer holds; its public half ships in `share/release-key.pub` and in `get.sh`. `get.sh` and `airlock update` verify the signature with macOS's own `ssh-keygen` and install nothing that fails. `airlock update` never executes downloaded code before that check. Check a package by hand: `airlock verify airlock.tar.gz airlock.tar.gz.sig`. Releases also carry a GitHub build attestation.

The first `curl | zsh` necessarily trusts GitHub to serve the real `get.sh`; from then on updates only trust the key already on your Mac.

### Update

`airlock update` installs the latest release (or `airlock update v1.0.0` a specific one); in a git checkout it runs `git pull`. Once a day airlock checks in the background whether a newer release exists and the start banner says so. `AIRLOCK_UPDATE_CHECK=0` turns the check off.

### Tab completion

`get.sh` and `install.sh` link `_airlock` to `~/.local/share/zsh/site-functions`. Add once to `~/.zshrc`, before `compinit` (oh-my-zsh: before `source $ZSH/oh-my-zsh.sh`):

```
fpath=(~/.local/share/zsh/site-functions $fpath)
```

Completes subcommands, client names, tool names and modes.

## Setting up a client

`airlock new acme` creates the volume and then asks what a workspace needs before the first commit:

```
airlock: setting up acme. Enter keeps what is in brackets.
git name for acme [Jane Doe]:
git email for acme: jane@acme.example
copy the SSH public key of acme to the clipboard, to add it at the client's git host? (y/n) [y]:
log in to GitHub CLI for acme now (gh auth login)? (y/n) [n]: y
log in to Claude Code for acme now (claude auth login)? (y/n) [n]: y
```

- The git identity goes into the client's own `.airlock/gitconfig`, which includes your `~/.gitconfig` (so the name offered in brackets may be your own). Without one, commits fall back to your own identity.
- `gh auth login` and `claude auth login` run inside the client's sandbox, so token and keychain item land in that workspace, never in your own login. A tool you share with the workspace (`airlock share acme gh`) is skipped: it already uses your own login.
- Run it again any time with `airlock setup acme`. `airlock new acme --no-setup` skips the questions; they are also skipped when `airlock new` does not run in a terminal (Raycast, scripts).

## Working in a workspace

In an airlock shell, `airlock` (short: `al`) works on the current workspace:

| Command | What it does |
|---|---|
| `airlock pull` / `fetch` | `git pull --ff-only` / `git fetch --all --prune` in every repo under `repos/`, in parallel; repos without upstream are skipped |
| `airlock status` | branch, uncommitted changes (●), ahead (↑) / behind (↓), last commit per repo |
| `airlock space` | how full the volume is and its largest folders and files |
| `airlock info` | what is closed in this workspace and which command outside opens it (also what Claude Code is told) |
| `airlock reload` | start this shell again, in the same window and folder, with what you changed outside (tools, sockets, network mode) |
| `airlock each <cmd>` | run a command in every repo, e.g. `airlock each git switch main` |
| `airlock clone <url \| owner/repo> [dir]` | clone into `repos/` and cd there; `owner/repo` goes through `gh` with the workspace's login (GHE: set `GH_HOST` in `secrets.env`) |
| `airlock clone --org <owner> [--match x]` | clone every repo of an org that is not in `repos/` yet, 4 at a time, archived repos skipped |
| `airlock cd [repo]` | jump to a repo (tab completion) or the workspace root |
| `airlock note <text>` | log what you did; shows up per day in `airlock time` and its CSV |
| `airlock time` | hours today, this week, this month, and today's notes |
| `airlock key` | show and copy the workspace's SSH public key |
| `airlock scan [repo]` | files in the repos that run code by themselves: new, changed since you approved, or approved (see [Repository scan](#repository-scan)) |
| `airlock net` | network mode, allowed hosts and what was refused (see [network control](network.md)) |
| `airlock env` | workspace, isolated/shared tools, names of loaded secrets |
| `airlock banner` | show the start banner again |

Paths: `~` is the client's own `$HOME` (`.airlock/home`, where tool configs live); `~ws` is the workspace root and `~repos` its `repos/` folder, also reachable as `~/repos`.

Commands that need the Mac outside the sandbox (`close`, `tools`, `secret`, `update`, …) say so and do nothing.

### Start banner

Every interactive airlock shell starts with the AIRLOCK logo and a status block: volume usage, isolated vs. shared tools, SSH key fingerprint, Claude account, secret names (never values) and every repo under `repos/` with branch, uncommitted changes (●), ahead (↑) / behind (↓) and last commit. In network mode `log` it also says when enough hosts have been recorded to build the list ([from log to enforce](network.md#modes)). From 90 % usage on, the banner and `airlock status` warn that the volume is nearly full: a full volume makes tools fail in ways that do not mention the disk (Claude Code cannot save its login, builds stop). Turn it off with `AIRLOCK_BANNER=0` in the config. Source: `share/banner.zsh`.

### Claude Code knows where it is

Inside a workspace, `claude` starts with a short briefing: that it runs in an airlock, what is closed right now (clipboard, Docker and other sockets, hosts, files outside, logins) and which command of yours opens it. When something fails because of the sandbox, the agent tells you that command and what it opens up, and does not try to get around it. The briefing is made at every start from the state of the workspace; `airlock info` inside prints it. It is read-only for the workspace, and changes nothing by itself: opening something stays your step, outside. `AIRLOCK_CLAUDE_BRIEF=0` in the config turns it off.

A running sandbox cannot be widened, so what you open outside (`airlock share`, `airlock net … socket`, a network mode) reaches a shell only when it starts. `airlock reload`, typed into the workspace shell, does that in place. It ends what runs in that shell; Claude Code goes on with `claude --continue`.

### Disk space

A client volume holds up to 50 GB (`AIRLOCK_SIZE` for new ones). Its image in `~/Airlock/` grows as the volume fills and does not shrink when you delete files inside. Build caches are the usual reason a volume fills up: `airlock space` in the workspace lists the largest folders and files. To give freed room back to your disk, close the client and compact its image:

```zsh
airlock close acme
airlock compact acme      # or: airlock compact --all, skips open clients
```

### Time tracking

Every airlock shell writes a heartbeat once a minute while you are at the keyboard (no input for `AIRLOCK_IDLE_MIN`, default 5, counts as a break). A minute counts once, however many shells you have open for that client. The data stays in the client volume (`.airlock/time/`).

```
airlock time acme                 # this month, hours per day
airlock time acme today
airlock time acme 2026-11 --round 15 --csv > acme-2026-11.csv
airlock time acme --from 2026-12-01 --to 2026-12-15
```

It measures your active time in airlock shells: work in other apps (browser, calls) or long unattended Claude runs while you are away are not counted. The start banner shows today's hours.

### Auto-lock

```
airlock autolock on        # LaunchAgent, checks every 20 s
airlock autolock status    # settings + last events
airlock autolock off
```

When the screen locks, every mounted workspace is unmounted, so a Mac left open in a co-working space shows nothing of any client. Optionally also after N minutes without input (`AIRLOCK_LOCK_IDLE_MIN`). Unmounting is forced by default, which leaves open airlock shells without their folder; set `AIRLOCK_LOCK_FORCE=0` to only unmount idle volumes. Events go to `~/Library/Logs/airlock.log` and a macOS notification.

### Menu bar

A small native app shows in the menu bar what is decrypted right now:

```
🔒                    everything locked (the lock alone)
🔓 acme 1h 20m        one workspace open, hours worked today
🔓 2 open 3h 05m      several, hours summed
```

Its menu lists the open workspaces with today's hours (open a terminal, hours today, close), the closed ones (click to open) and **Lock all** (`airlock close --all`). If something cannot be closed because a program still uses the volume, a notification says so; force it in a terminal with `airlock close -f`. It refreshes every 30 seconds, when you open the menu, and at once when a volume is mounted or unmounted.

```
airlock menubar on          # start it now and at every login
airlock menubar status
airlock menubar off
```

The app ships with every release, signed with airlock's Developer ID and notarized by Apple, like `airlock-proxy`; nothing needs to be built or installed besides airlock. It runs from the installed version, so after `airlock update` it is restarted with the new one. In a git checkout, `airlock menubar on` builds it first with the Xcode or Command Line Tools on your Mac.

The app only calls the airlock CLI: `airlock list --porcelain` (also there for your own scripts: `client TAB open|closed TAB minutes today`), `open`, `close`, `time`.

## Logins, tools and secrets per client

Because `$HOME` is per client, `gh auth login`, `aws configure sso`, `ngrok config add-authtoken`, `docker login`, `npm login` etc. each write to the client volume. Tools that store their token in the macOS keychain (Claude Code, `gh`) write to the client's own keychain, see below. One exception: Docker Desktop's `credsStore: desktop` in `~/.docker/config.json` goes through Docker Desktop outside the sandbox; remove that line in the client's config to keep `docker login` per client.

Secrets a client needs as environment variables go into `<client>/.airlock/secrets.env`, as `KEY=value` or `KEY=op://Vault/Item/field`. 1Password references are resolved outside the sandbox when the shell starts.

### Tools: isolated or shared

Every tool is either **isolated** (its config and login live in the client's own `$HOME` inside the volume), **shared-ro** (your real files are mirrored in read-only) or **shared** (mirrored in read-write). Defaults: everything that holds credentials is isolated, toolchains and your shell setup are shared read-only.

```
airlock tools acme                 # table: tool, mode, kind, set by (default/global/workspace), paths
airlock isolate acme aws gh        # these keep their own config/login in acme
airlock share acme aws             # acme uses your real ~/.aws (warns: holds credentials)
airlock share acme --ro zsh        # read-only pass-through
airlock tools acme aws default     # back to the default
```

- Registry: `share/tools.conf` (aws, gh, ngrok, docker, kube, npm, gcloud, azure, terraform, claude, ssh, node, rust, ...). Add or override tools in `~/.config/airlock/tools.conf`, same format.
- Global defaults for all clients: `AIRLOCK_TOOL_DEFAULT[aws]=shared-ro` in `~/.config/airlock/config`.
- Per workspace state: `<client>/.airlock/tools`.
- Switching never deletes client data: an isolated config that gets replaced by a shared one is parked as `<path>.airlock-isolated` and comes back when you isolate again.
- Changes apply on the next `airlock open` / `airlock shell`.
- Special tools: `keychain` isolated gives the workspace its own keychain and keeps your login keychain out of reach; `claude` isolated sets `CLAUDE_CONFIG_DIR` to the workspace; `ssh` isolated means per-client key, no agent; `claude-bin` shared lets Claude update itself (share `localbin` too, the updater rewrites `~/.local/bin/claude`); `zsh` isolated means the shell reads rc files from the client `$HOME` only.

Toolchains in your real home (nvm, fnm, rustup, oh-my-zsh, ...) are read-only inside airlock. Install new versions outside, use them inside. Cargo's registry cache lives per client.

### Keychain per client

Every workspace has its own keychain, `.airlock/home/Library/Keychains/airlock.keychain-db`, inside the encrypted volume. It is the default keychain for everything started in the workspace, so Claude Code, `gh` and other tools keep their logins there. Your login keychain, where airlock keeps the volume passwords of all clients, cannot be opened from inside.

- airlock creates the keychain on the first start, unlocks it before every start and locks it on `airlock close`. Its random password is in `.airlock/keychain.pw`, which the workspace cannot read.
- After updating from a version before 0.9, a workspace no longer sees logins stored in your login keychain: log in once per workspace (`claude` → `/login`, `gh auth login`). `gh auth status` shows every host: one whose token stayed behind in the login keychain is listed as invalid. Log in to it again, or drop it with `gh auth logout -h <host> -u <user>` if this client does not need it. With a stale `github.com` entry, `gh` commands outside a repo ask `github.com` and fail with HTTP 401 even though your GitHub Enterprise login works.
- `airlock share <client> keychain` passes your login keychain through as before. Code in that workspace can then read whatever the keychain gives out without asking, including the volume passwords of all clients. The client's own keychain is kept and comes back with `airlock isolate <client> keychain`.
- If `keychain.pw` is lost, the keychain cannot be unlocked: move `airlock.keychain-db` away and log in again.

### Your shell setup

Your normal `~/.zshrc` is loaded inside airlock. A few things need care:

- Things that should not run in a client sandbox (personal AWS helpers, tokens) can be skipped with `[[ -z $AIRLOCK ]] && source ~/.aws/whatever.zsh`.
- fnm: use `eval "$(fnm env --use-on-cd --shell zsh)"`; without `--shell` fnm cannot detect the shell inside the sandbox.
- Anything else that fails with `operation not permitted` goes into `AIRLOCK_ALLOW_READ` (all clients) or `.airlock/allow-read` (one client).

### Claude in Chrome

Claude Code finds the Chrome extension through files in your real home (`~/Library/Application Support/Google/Chrome/…`), which a workspace does not see, so `/chrome` reports "Extension: Not detected". Turn it on per client:

```
airlock share acme --ro chrome
```

This mirrors only the native-messaging registration, the extension's folder and Chrome's `Local State`, read-only, not your profile, cookies or history. But Claude in Chrome then drives your real Chrome, logged in to whatever you are logged in to, other clients included. A Chrome profile per client is on the [roadmap](ROADMAP.md).

## Repository scan

A cloned repo can bring files that run code or steer an agent without you asking. `airlock scan` lists them, per repo:

| What | Why it matters |
|---|---|
| `.claude/settings.json`, `.claude/settings.local.json` | hooks, permissions, `env`, `apiKeyHelper`, status line commands |
| `.mcp.json` | MCP servers Claude Code would start |
| `.envrc` | direnv runs it when you `cd` into the folder |
| `.git/hooks/*` (not the samples), `core.hooksPath` and the hooks there (husky) | git runs them on commit, checkout, push |
| `.vscode/tasks.json` | tasks can run when the folder is opened |
| `package.json` | lifecycle scripts (`preinstall`, `install`, `postinstall`, `prepare`) run on `npm install` |
| `CLAUDE.md`, `AGENTS.md` | shown as present only |

```
[airlock:acme] ~ws % airlock scan
  api
    new      .claude/settings.json              Claude settings: hooks, permissions
    changed  .envrc                             direnv
    ok       package.json#scripts               npm lifecycle scripts: "postinstall": "node scripts/setup.js"
  1 new, 1 changed since you approved, 1 approved
  look at them, then approve in a normal terminal: airlock scan acme approve
```

`airlock clone` runs the scan on the new repo, and the start banner says how many files wait for a look.

Look at the files, then approve them **outside** the workspace, in a normal terminal: `airlock scan acme approve` (or `… approve api` for one repo). airlock records a hash per file in `~/.config/airlock/state/`, where the workspace cannot reach it. If an approved file changes later, by a `git pull` or by an agent, it shows as `changed`.

This is a warning, not a lock: nothing stops you from working in a repo with unapproved files. What contains the damage is the sandbox. A link that points out of its repo is reported but never read, and cannot be approved. Limits: files ignored by git are only found at the top of a repo and in the hooks folders; the banner looks at the top of each repo only; for `package.json` only the lifecycle scripts are compared (the whole file if it cannot be read as plain JSON).

## Config

`~/.config/airlock/config` (plain zsh, see `config.example`):

```zsh
AIRLOCK_TERMINAL=ghostty            # terminal | iterm | ghostty
AIRLOCK_SECRETS=op                  # keychain | op
AIRLOCK_OP_VAULT=Airlock
AIRLOCK_ALLOW_READ+=(.config/nvim)  # more read-only paths for every client
```

All settings with their defaults are in [`config.example`](../config.example).
