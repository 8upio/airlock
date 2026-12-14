```
 █████╗ ██╗██████╗ ██╗      ██████╗  ██████╗██╗  ██╗
██╔══██╗██║██╔══██╗██║     ██╔═══██╗██╔════╝██║ ██╔╝
███████║██║██████╔╝██║     ██║   ██║██║     █████╔╝
██╔══██║██║██╔══██╗██║     ██║   ██║██║     ██╔═██╗
██║  ██║██║██║  ██║███████╗╚██████╔╝╚██████╗██║  ██╗
╚═╝  ╚═╝╚═╝╚═╝  ╚═╝╚══════╝ ╚═════╝  ╚═════╝╚═╝  ╚═╝
```

One encrypted, sandboxed workspace per client on macOS, for people who work for several clients on one Mac and let Claude Code run in their repos.

The code of client A, and the agent working in it, should not be able to read the repos, SSH keys, cloud logins or tokens of client B, or yours. On a normal Mac it can: everything you start runs as you. airlock gives every client its own encrypted volume and starts every shell for that client inside a macOS sandbox that sees this one volume and nothing else of your home.

```
airlock new acme          # encrypted volume for the client, password in Keychain or 1Password
airlock open acme         # mount it and open a sandboxed terminal window in ~/clients/acme
airlock run acme -- claude
airlock close --all       # unmount everything at the end of the day
```

`airlock open acme` locks that terminal, and everything started from it, into the client's folder: other clients, `~/.ssh`, `~/.aws`, your Documents and every other folder in your home are unreadable. Each client gets its own Claude Code login and config, git identity, SSH key, keychain, shell history, caches and secrets.

**Contents:** [What you get](#what-you-get) · [Install](#install) · [First client](#first-client) · [Working in a workspace](#working-in-a-workspace) · [Logins, tools and secrets per client](#logins-tools-and-secrets-per-client) · [What a workspace cannot do](#what-a-workspace-cannot-do) · [Repository scan](#repository-scan) · [Network control](#network-control) · [Backup and recovery](#backup-and-recovery) · [Config](#config) · [Limits](#limits) · [How it works](#how-it-works) · [For maintainers](#for-maintainers)

## What you get

| You worry about | What airlock does |
|---|---|
| An agent or a dependency in one client's repo reading another client's code | Each shell sees one client volume. Your home and other clients are unreadable ([what a workspace cannot do](#what-a-workspace-cannot-do)) |
| Your own tokens ending up in a client's processes | Own `$HOME`, keychain, SSH key and logins per client; credentials of the shell you start from are removed ([logins, tools and secrets](#logins-tools-and-secrets-per-client)) |
| A cloned repo that runs code by itself: hooks, MCP servers, `.envrc` | `airlock scan` lists such files and tells you when an approved one changes ([repository scan](#repository-scan)) |
| Code sending client data somewhere | Per client, only listed hosts are reachable, through a proxy outside the sandbox. Opt-in for now ([network control](#network-control)) |
| A lost or unattended Mac | Volumes are encrypted at rest; with [auto-lock](#auto-lock) on they unmount when the screen locks |
| Committing as the wrong person, billing the wrong hours | Git identity and time tracking per client ([working in a workspace](#working-in-a-workspace)) |

airlock is a zsh script without dependencies; only network control uses a small Go program. It is macOS only. What it does not protect against is listed under [Limits](#limits), the threat model and the open findings in [docs/SECURITY-PLAN.md](docs/SECURITY-PLAN.md).

## Install

```
curl -fsSL https://github.com/8upio/airlock/releases/latest/download/get.sh | zsh
airlock doctor
```

Installs the latest release to `~/.local/share/airlock/<version>`, links `~/.local/bin/airlock` and copies an example config to `~/.config/airlock/config` if there is none. Run the same line again to update. A specific version: `AIRLOCK_VERSION=v1.0.0` in front of `zsh`. The download is checked against the release's SHA-256.

From a checkout instead (for hacking on airlock): `git clone git@github.com:8upio/airlock.git && airlock/install.sh`. With Go installed this also builds `airlock-proxy`, which only [network control](#network-control) needs.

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

## First client

```
airlock new acme          # encrypted 50 GB sparse volume, password in Keychain or 1Password
airlock open acme         # mount + new sandboxed terminal window in ~/clients/acme
airlock key acme          # show + copy the client's SSH public key, add it at the client's git host
```

Then, inside the new window (the prompt starts with `[airlock:acme]`):

```
gh auth login             # or: aws configure sso, npm login ... each login stays in this client
airlock clone owner/repo  # into repos/, scanned for files that run code by themselves
claude                    # own login per client
```

Before you rely on it, put the volume password somewhere besides this Mac's keychain: see [Backup and recovery](#backup-and-recovery). `airlock doctor` checks this and the rest of the setup. To also limit where the workspace can connect to, see [Network control](#network-control).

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
| `airlock net` | network mode, allowed hosts and what was refused (see [Network control](#network-control)) |
| `airlock env` | workspace, isolated/shared tools, names of loaded secrets |
| `airlock banner` | show the start banner again |

Paths: `~` is the client's own `$HOME` (`.airlock/home`, where tool configs live); `~ws` is the workspace root and `~repos` its `repos/` folder, also reachable as `~/repos`.

Commands that need the Mac outside the sandbox (`close`, `tools`, `secret`, `update`, …) say so and do nothing.

### Start banner

Every interactive airlock shell starts with the AIRLOCK logo and a status block: volume usage, isolated vs. shared tools, SSH key fingerprint, Claude account, secret names (never values) and every repo under `repos/` with branch, uncommitted changes (●), ahead (↑) / behind (↓) and last commit. From 90 % usage on, the banner and `airlock status` warn that the volume is nearly full: a full volume makes tools fail in ways that do not mention the disk (Claude Code cannot save its login, builds stop). Turn it off with `AIRLOCK_BANNER=0` in the config. Source: `share/banner.zsh`.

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

This mirrors only the native-messaging registration, the extension's folder and Chrome's `Local State`, read-only, not your profile, cookies or history. But Claude in Chrome then drives your real Chrome, logged in to whatever you are logged in to, other clients included. A Chrome profile per client is on the roadmap.

## What a workspace cannot do

Tested on macOS in CI (`tests/integration.zsh`); the full plan and the known gaps are in [docs/SECURITY-PLAN.md](docs/SECURITY-PLAN.md).

- read or write your real home, `~/.ssh`, other clients' volumes
- change its own airlock settings (`.airlock/tools`, `allow-read`, `secrets.env`): they are read-only inside, and if they changed outside airlock asks before the next start
- signal processes outside the sandbox, send AppleEvents to other apps
- read the clipboard, unless you run `airlock share <client> clipboard`
- inherit the credentials of the shell you start it from: `GH_TOKEN`, `AWS_*`, `KUBECONFIG`, `DATABASE_URL` and every variable named like `*TOKEN*`, `*SECRET*`, `*PASSWORD*`, `*AUTH*`, `*API_KEY*` or `*_KEY` (in any case) are removed, and so are addresses with a user, token or password in them (`https://token@…`, `…?access_token=…`), interpreter hooks and search paths (`NODE_OPTIONS`, `PYTHONPATH`, `BASH_ENV`, `DYLD_*`, …) and git helpers (`GIT_ASKPASS`, `GIT_CONFIG_*`, …). This goes by name: a secret in a variable with a harmless name still gets through. What a client needs goes into its `secrets.env`; `airlock env` inside lists the names that were removed; `AIRLOCK_ENV_KEEP+=(NAME)` in the config makes an exception. Variables that your own `.zshrc` exports are set again when the shell inside reads it, unless you isolate `zsh`
- open your login keychain: each workspace has its own keychain inside its volume (see [Keychain per client](#keychain-per-client))
- connect to a Unix socket outside its volume: Docker, password-manager, gpg and ssh agents, a tmux server or a database that runs outside. Sharing a tool opens that tool's sockets; `airlock net <client> socket <path>` opens a single one
- approve the files the [repository scan](#repository-scan) reports: approvals are kept outside the workspace
- with a [network mode](#network-control) set: connect anywhere except through airlock's proxy, look up names, reach local ports you did not list, hand a URL to your browser with `open`, or change its own list of hosts

Without a network mode (the default for now) the network is open.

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

## Network control

By default a workspace has the same network access as you. Set a network mode and that changes: the sandbox then allows outbound connections to one place only, a small proxy (`airlock-proxy`) that airlock starts outside the sandbox for each session, and the proxy decides by host name and port. `HTTPS_PROXY` and friends are set inside; `ssh`, `scp` and git over SSH go through it as well.

```
airlock net acme mode log      # every host passes and is recorded: use it for a few days
airlock net acme learn         # turn what was recorded into the list, host by host
airlock net acme mode enforce  # from now on only listed hosts
```

| Mode | A host that is not on the list | Use |
|---|---|---|
| `off` | the network is open, no proxy | default |
| `log` | passes, recorded | the first days with a client |
| `ask` | waits up to 30 s for your decision: always, this session, deny | building the list while you work |
| `enforce` | refused, recorded | normal operation |

```
airlock net acme                          # mode, list, running sessions
airlock net acme allow api.example.com    # ports 80 and 443
airlock net acme allow git.example.com:22 '*.example.com' db.example.com:5432
airlock net acme deny registry.npmjs.org  # a deny wins, also over the defaults
airlock net acme remove api.example.com
airlock net acme port 3000                # a local port the workspace may reach (dev server, database)
airlock net acme socket /tmp/mysql.sock   # a Unix socket outside the workspace (works in every mode)
airlock net acme log                      # what passed and what was refused
airlock net acme watch                    # mode ask: decide here (a, o, d)
```

**Sockets without a restart.** A socket you list is offered to shells of that client that are already running, within a second, as `<client>/.airlock/run/<file name>`. For Docker nothing else is needed: `DOCKER_HOST` points there in every workspace shell, so after `airlock net acme socket ~/.docker/run/docker.sock` a running `docker` or Claude Code session just works on the next try. For other programs point them at that path. This goes through a small relay outside the sandbox that forwards to exactly the listed paths. It only serves sockets below your home, outside the client volumes, and not behind a link: anywhere a workspace can write (`/tmp`, Homebrew's folders), a session that started earlier could have put a link under that name. Other sockets open with the next start or `airlock reload`; if that is Docker's socket, `DOCKER_HOST` then points at the listed path itself. That is also the case while any client has the `docker` tool shared read-write (`airlock share <client> docker`), since that workspace can write to `~/.docker`. Remember what the Docker socket means: a container can mount folders of your Mac.

Changes to the list apply to open shells at once; switching to or from `off` and local ports apply at the next start. Inside the workspace `airlock net` shows the list and what was refused, with the command that would allow it; changing the list works outside only.

**Mode ask.** `airlock open` opens a second window with `airlock net <client> watch`, where waiting connections are listed and you answer with one key. If no watch window is open, a macOS dialog asks instead (`AIRLOCK_NET_DIALOG=0` turns that off). The question never appears inside the workspace, where the agent could answer it.

**The log.** `<client>/.airlock/net.log`, inside the encrypted volume, one line per connection. At 4 MB it is moved to `net.log.1`, replacing the one before, so it never takes more than about 8 MB. `airlock net <client> log` and `learn` read both.

**For every client.** `share/network.defaults` lists GitHub, the Claude API and the usual package registries. To change it, copy it to `~/.config/airlock/network.defaults`. `AIRLOCK_NET=log` in the config sets the mode for clients that have none of their own.

**This Mac.** Other programs on your Mac listen on local ports: databases, dev servers of other clients. With a network mode a workspace reaches none of them, neither directly nor through the proxy, except the ports you list with `airlock net <client> port`. Servers the workspace starts itself can be reached from your browser as before.

What it does not do:

- An allowed host can also receive data: a gist on github.com, a prompt to the Claude API, a package upload. A wildcard such as `*.amazonaws.com` allows every bucket there is. The list narrows where data can go; it does not inspect what goes there.
- The proxy does not open TLS. It sees host and port, nothing else.
- Programs that ignore the proxy variables and are not `ssh` cannot connect: raw database connections to other machines, UDP, ping. `.airlock/bin/airlock-proxy connect <host> <port>` gives such a program a pipe through the proxy, if it can use one.
- `open <url>` does not work inside: it would hand the address to your browser, which is not behind the proxy. Logins that want to open a browser print the URL instead; copy it.
- Other system services stay reachable until the strict profile (step 5 of the security plan). A program that finds one willing to fetch a URL for it gets around the proxy.
- A proxy of your own (`HTTPS_PROXY` in `secrets.env`, a company proxy) is not chained yet.
- A per-host `ProxyCommand` or `ProxyJump` in the client's ssh config is replaced by the way through the proxy.

`airlock-proxy` is written in Go (`proxy/`, standard library only). Releases ship it built for both Mac architectures inside the signed package; `scripts/release` builds it again from the tagged source and signs only if the bytes match. In a checkout, `./install.sh` builds it when Go is installed (`scripts/build-proxy`).

## Backup and recovery

Each volume has a random password nobody types. `AIRLOCK_SECRETS` lists where it is stored, one or more of:

| Store | What | Needs |
|---|---|---|
| `keychain` (default) | macOS login keychain of this Mac | nothing |
| `bw` | Bitwarden, item `airlock-<client>` | `bw` CLI, unlocked: `export BW_SESSION=$(bw unlock --raw)` |
| `op` | 1Password, vault `Airlock`, item `airlock-<client>` | `op` CLI |

Example: `AIRLOCK_SECRETS="keychain bw"`. New passwords go to every listed store; opening a volume reads the keychain first and falls back to the others.

A keychain alone does not survive losing the Mac or its keychain, and without the password nobody can open the volume. Two ways to have a copy elsewhere, combinable:

```
# 1. Recovery file, no password manager needed: all volume passwords,
#    encrypted with a passphrase you choose (AES-256, PBKDF2 600k rounds)
airlock secret export ~/Library/Mobile\ Documents/airlock-recovery.enc
airlock secret import airlock-recovery.enc        # on a new Mac / after losing the keychain

# 2. Password manager
airlock secret --all backup bw                     # or: backup op
airlock secret --all restore                       # back into the keychain

airlock secret acme show                           # print one (asks first)
```

`airlock doctor` warns about every client whose volume password is only in this Mac's keychain. A recovery file and a `backup` both count; airlock notes them when they are made and does not ask the password manager again, so deleting the item there later goes unnoticed. With `AIRLOCK_SECRETS="keychain op"` in the config new clients are saved to both right away.

1Password with a service account: create a vault (e.g. `Airlock`) yourself, then a dedicated service account for it (`op service-account create airlock --vault "Airlock:read_items,write_items"`; service accounts cannot be given more vaults later). Keep its token in the keychain and load it only in the airlock config: `export OP_SERVICE_ACCOUNT_TOKEN=$(security find-generic-password -s airlock-op-token -w)`. airlock never passes your own `OP_SERVICE_ACCOUNT_TOKEN`, `OP_SESSION_*`, `OP_CONNECT_*` or `BW_SESSION` into a workspace shell. A client-scoped token set on purpose in that client's `.airlock/secrets.env` (e.g. `OP_SERVICE_ACCOUNT_TOKEN=op://Private/acme-sa/credential`) does get through.

`airlock new` warns while a new workspace has no copy outside the keychain, and `airlock doctor` fails until every workspace has one. Re-run `airlock secret export` after adding clients. Back up the `.sparsebundle` files too (Time Machine is fine: they stay encrypted).

## Config

`~/.config/airlock/config` (plain zsh, see `config.example`):

```zsh
AIRLOCK_TERMINAL=ghostty            # terminal | iterm | ghostty
AIRLOCK_SECRETS=op                  # keychain | op
AIRLOCK_OP_VAULT=Airlock
AIRLOCK_ALLOW_READ+=(.config/nvim)  # more read-only paths for every client
```

All settings with their defaults are in [`config.example`](config.example).

## Limits

- **The network is open until you set a network mode** (`airlock net <client> mode log`, see [Network control](#network-control)). Until then code in the sandbox can send whatever it can read in the client volume anywhere.
- **Other Mach services stay reachable.** The profile still allows everything by default; a strict profile is step 5 of the security plan. Unix sockets outside the client volume are not reachable from inside (1Password, Docker, tmux), unless the tool is shared or the socket is listed. A database you run on your Mac with a socket in `/tmp` needs `airlock net <client> socket <path>`; tmux inside a workspace gets its socket in the volume (`TMUX_TMPDIR`). With `chrome` shared, the bridge socket of Claude in Chrome is reachable, nothing else in the temp directories.
- **Apps with their own keychain access group** (signed apps using the data protection keychain) do not use the per-client keychain file. Command-line tools do.
- **Claude Code's own sandbox will not start inside airlock** (macOS does not nest Seatbelt). Claude falls back to running unsandboxed inside the airlock sandbox, which is the point.
- **Toolchains in your real home are read-only.** Claude's auto-updater is switched off inside (`DISABLE_AUTOUPDATER=1`); run `claude update` outside. `nvm install`, `rustup update` etc. do not work inside airlock. Update tools outside.
- `sandbox-exec` is marked deprecated by Apple but is what Claude Code, Chrome and others build on.

## How it works

| Layer | What | Mechanism |
|---|---|---|
| Data at rest | one APFS volume per client | `hdiutil` encrypted sparsebundle in `~/Airlock/`, mounted at `~/clients/<client>` |
| Volume key | random 264-bit password | macOS Keychain (default) or 1Password (`AIRLOCK_SECRETS=op`) |
| Filesystem view | only the client volume (rw) plus toolchains/dotfiles (ro) | Seatbelt profile via `sandbox-exec`, generated per client (`airlock profile acme`) |
| Claude Code | own login, settings, MCP, history | `CLAUDE_CONFIG_DIR=<client>/.airlock/claude` |
| Git | own identity | `GIT_CONFIG_GLOBAL=<client>/.airlock/gitconfig` (includes your `~/.gitconfig`) |
| SSH | own key, config, known_hosts; no agent | `<client>/.airlock/ssh/`, `ssh`/`scp`/`sftp` shims and `GIT_SSH_COMMAND` use `-F` on it; `~/.ssh` and `SSH_AUTH_SOCK` are not visible |
| Keychain | own keychain per client, your login keychain is out of reach | `<client>/.airlock/home/Library/Keychains/airlock.keychain-db`, unlocked by airlock before the start, locked on close |
| Secrets | env vars per client | `<client>/.airlock/secrets.env`, `op://` references resolved by `op run` **outside** the sandbox |
| Tool configs | everything tools write to `~` (gh, aws, ngrok, docker, kube, npm, caches) | own `$HOME=<client>/.airlock/home`; your toolchains and dotfiles are mirrored in as read-only symlinks |
| History | shell history | `<client>/.airlock/zsh_history` |

Layout of a client volume:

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

## For maintainers

Checks, architecture and working rules are in [CLAUDE.md](CLAUDE.md), planned work in [docs/ROADMAP.md](docs/ROADMAP.md).

### Releasing

1. Bump `AIRLOCK_VERSION` in `bin/airlock`, commit, push `main`.
2. `scripts/release`: tags the commit, waits for CI to build the package (published as a pre-release), checks that every file in it is identical to the tagged commit, signs it through the 1Password SSH agent (Touch ID), uploads `airlock.tar.gz.sig` and marks the release as latest. Until that last step no installer picks the release up.

The private key never reaches GitHub. One-time setup: `scripts/set-release-key` writes the public key (from 1Password item `airlock-signing-key`) into the repo. Pull requests and pushes run the tests without publishing.

### Developer ID signature of airlock-proxy (optional)

Without further setup `airlock-proxy` carries the ad hoc signature of the Go linker, which is all macOS needs to run it. To ship it signed with an Apple Developer ID and notarized (a fixed identity for firewalls, endpoint security and MDM allow lists):

1. Create a "Developer ID Application" certificate for your team (only the Account Holder can) and export it with its private key from Keychain Access as a `.p12` with a password.
2. Create an App Store Connect API key for notarization (Users and Access > Integrations > Team Keys, role Developer) and download the `.p8`.
3. Set five repository secrets:
   ```zsh
   base64 -i developer-id.p12 | gh secret set MACOS_CERT_P12
   gh secret set MACOS_CERT_PASSWORD      # the .p12 password
   gh secret set NOTARY_KEY_P8 < AuthKey_XXXXXXXXXX.p8
   gh secret set NOTARY_KEY_ID            # the key's ID
   gh secret set NOTARY_ISSUER_ID         # the issuer ID shown above the key list
   ```
4. Commit the team ID (ten characters) as the only line of `share/codesign-team`.

From then on a tag build signs both binaries on a macOS runner and has Apple notarize them, and fails if a secret is missing. Unlike the release key, this certificate lives in GitHub's secret store. What it cannot do is change the program unnoticed: `scripts/release` checks on your Mac that the signature is valid, from that team and notarized, and that the signed binaries are the same code as its own rebuild from the tag (same code directory hash after signing a copy of each the same way). Only then does it sign the package with the release key.

## License

Apache License 2.0, see [LICENSE](LICENSE). Copyright 2026 8up Ventures GmbH. The name airlock and its logo are not covered by the license.
