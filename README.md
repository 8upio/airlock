```
 █████╗ ██╗██████╗ ██╗      ██████╗  ██████╗██╗  ██╗
██╔══██╗██║██╔══██╗██║     ██╔═══██╗██╔════╝██║ ██╔╝
███████║██║██████╔╝██║     ██║   ██║██║     █████╔╝
██╔══██║██║██╔══██╗██║     ██║   ██║██║     ██╔═██╗
██║  ██║██║██║  ██║███████╗╚██████╔╝╚██████╗██║  ██╗
╚═╝  ╚═╝╚═╝╚═╝  ╚═╝╚══════╝ ╚═════╝  ╚═════╝╚═╝  ╚═╝
```

One encrypted, sandboxed workspace per client on macOS, for people who work for several clients on one Mac and let Claude Code run in their repos.

- **Encrypted at rest.** Every client gets its own encrypted APFS volume, mounted at `~/clients/<client>` only while you work on it.
- **Sandboxed.** Every shell for a client starts inside a macOS Seatbelt sandbox that sees this one volume and nothing else of your home: not other clients, not `~/.ssh`, `~/.aws` or your Documents.
- **Credentials per client.** Each client has its own Claude Code login, git identity, SSH key, keychain, cloud logins, shell history and secrets. The credentials of the shell you start from never get in.

On a normal Mac, everything you start runs as you: the code of client A, and the agent working in it, can read the repos, SSH keys, cloud logins and tokens of client B, or yours. airlock closes that.

## Overview

```
 your Mac                                      ~/Airlock/                 (encrypted images)
 ├─ ~/.ssh  ~/.aws  ~/Documents  ...           ├─ acme.sparsebundle
 │     unreadable from any workspace           └─ globex.sparsebundle
 │
 └─ ~/clients/
     ├─ acme/   ◄── sandbox "acme": terminal, Claude Code, git, npm ...
     │   ├─ repos/                 the client's code
     │   └─ .airlock/home/         its own $HOME: logins, keychain, SSH key
     └─ globex/ ◄── sandbox "globex": sees only this folder
```

<p align="center"><img src="docs/assets/demo.gif" alt="Demo: airlock new and airlock open acme in your terminal; the workspace opens beside it and cannot read another client's files or the private SSH key in your home; github.com is reachable, an unknown host waits for a decision in the network questions window and is denied"></p>

## Quickstart

```zsh
curl -fsSL https://github.com/8upio/airlock/releases/latest/download/get.sh | zsh
airlock doctor            # checks the setup

airlock new acme          # encrypted volume, password in Keychain or 1Password, then a few questions:
                          #   git name and email, SSH key to the clipboard, gh and Claude Code login
airlock open acme         # mount it, open a sandboxed terminal window in ~/clients/acme
```

Then, in the new window (the prompt starts with `[airlock:acme]`):

```zsh
airlock clone owner/repo  # into repos/, scanned for files that run code by themselves
claude                    # logged in to this client's account only
```

At the end of the day:

```zsh
airlock close --all       # unmount every client
```

Before you rely on it, keep the volume password somewhere besides this Mac's keychain: see [backup and recovery](docs/backup.md). `airlock doctor` warns until you do.

## Features

- **Credential stripping.** Tokens, cloud credentials, password-manager sessions, interpreter hooks and git helpers of the shell you start from are removed before the sandbox starts (`GH_TOKEN`, `AWS_*`, `*TOKEN*`, `*SECRET*`, `NODE_OPTIONS`, `DYLD_*`, …). What a client needs goes into its own `secrets.env`, with `op://` references resolved outside the sandbox. [Details](docs/how-it-works.md#what-a-workspace-cannot-do)
- **Own tools and keychain.** Every tool is isolated, shared read-only or shared per client (`airlock isolate acme aws`, `airlock share acme --ro zsh`); each workspace has its own keychain, and your login keychain is out of reach. [Details](docs/usage.md#logins-tools-and-secrets-per-client)
- **`airlock scan`.** Lists the files in cloned repos that run code or steer an agent by themselves: Claude settings and hooks, `.mcp.json`, `.envrc`, git hooks, npm lifecycle scripts. You approve them outside the workspace, and a change after that shows up. [Details](docs/usage.md#repository-scan)
- **`airlock net`.** Per client, only listed hosts are reachable, through a proxy outside the sandbox. Modes `log`, `ask` and `enforce`; `airlock net acme learn` builds the list from what was used, and the start banner says when the log has enough for it. Opt-in for now. [Details](docs/network.md)
- **`airlock time`.** Active hours per client from the workspace shells, with notes and CSV export for invoicing. [Details](docs/usage.md#time-tracking)
- **Auto-lock.** `airlock autolock on` unmounts every client when the screen locks. [Details](docs/usage.md#auto-lock)
- **Menu bar.** A small native app (`airlock menubar install`) shows which clients are decrypted right now and today's hours, with **Lock all** one click away. [Details](docs/usage.md#menu-bar)
- **Claude Code knows where it is.** `claude` inside a workspace starts with a briefing on what is closed and which command of yours opens it, so the agent asks instead of working around the sandbox. [Details](docs/usage.md#claude-code-knows-where-it-is)

airlock is a zsh script without dependencies; only network control uses a small Go program. Releases are signed, and `airlock update` installs nothing that fails the check. It is macOS only.

## What it does not protect against

- **The network is open until you set a network mode** (`airlock net <client> mode log`). Until then code in the sandbox can send whatever it can read in the client volume anywhere.
- **Other system services stay reachable** until the strict profile (step 5 of the [security plan](docs/SECURITY-PLAN.md)).
- **An allowed host can also receive data.** The host list narrows where data can go; it does not inspect what goes there.
- **What you share is shared.** `airlock share <client> aws` or `keychain` gives that workspace your real credentials, and Claude in Chrome drives your real browser.

The full list is in [how it works](docs/how-it-works.md#limits), the threat model and the open findings in [docs/SECURITY-PLAN.md](docs/SECURITY-PLAN.md).

## Documentation

| Guide | What is in it |
|---|---|
| [Usage](docs/usage.md) | install and update, workspace commands, start banner, disk space, time tracking, auto-lock, menu bar, tools and keychains per client, shell setup, Claude in Chrome, repository scan, config |
| [Network control](docs/network.md) | proxy modes, host lists, local ports, Unix socket forwarding, limits |
| [Backup and recovery](docs/backup.md) | secret stores (`keychain`, `bw`, `op`), recovery file, 1Password service account |
| [How it works](docs/how-it-works.md) | what a workspace cannot do, the layers, volume layout, limits |
| [Security plan](docs/SECURITY-PLAN.md) | threat model, findings, hardening steps |
| [Roadmap](docs/ROADMAP.md) | planned work |
| [Releasing](docs/releasing.md) | for maintainers: release workflow, Developer ID signing and notarization |

Contributing: checks, architecture and working rules are in [CLAUDE.md](CLAUDE.md).

## License

Apache License 2.0, see [LICENSE](LICENSE). Copyright 2026 8up Ventures GmbH. The name airlock and its logo are not covered by the license.
