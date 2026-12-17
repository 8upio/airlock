# Client manifest (spec)

Status: spec for stage 1 of [airlock remote](REMOTE.md), nothing built yet. Back to the [README](../README.md).

**Contents:** [Why](#why) · [Where it lives](#where-it-lives) · [Example](#example) · [Reference](#reference) · [What a manifest may change](#what-a-manifest-may-change) · [Applying it](#applying-it) · [Reading it safely](#reading-it-safely) · [Commands](#commands) · [Tests](#tests) · [Open questions](#open-questions)

## Why

Every team member sets up a client a little differently: other tool versions, other Claude Code settings, MCP servers and skills, other hosts allowed. The agent then behaves differently for each of them. A manifest describes the client's workspace once, in git, and airlock builds every member's workspace from it: on each Mac now, on the server later (stages 4 and 5 of [REMOTE.md](REMOTE.md)).

The manifest describes what the **team** shares. What belongs to a **person** stays outside it: git identity, SSH key, `gh` and Claude logins, tools shared from their own home, local ports and sockets, extra read paths.

## Where it lives

A file `airlock.toml` at the root of a repository the team chooses. We recommend a small repository of its own (`acme/setup`): changing it changes every member's workspace, so it deserves its own branch protection and reviewers, separate from the code.

```
acme/setup
├── airlock.toml         the manifest
├── CLAUDE.md            team instructions for Claude Code
├── claude/
│   ├── settings.json    team settings for Claude Code
│   └── skills/          team skills, one folder each
└── mise.toml            tool versions for all repositories of the client
```

The setup repository is cloned into the workspace like any other (`repos/setup`). File paths in the manifest are relative to its root and may not leave it.

## Example

```toml
version = 1
client  = "acme"

[git]
email_domain = "acme.com"          # setup suggests name@acme.com and warns on another domain

[[repo]]
name = "api"
url  = "git@github.com:acme/api.git"
setup = ["mise install", "make deps"]

[[repo]]
name   = "web"
url    = "git@github.com:acme/web.git"
branch = "develop"
setup  = ["mise install", "pnpm install"]

[[repo]]
name = "mobile"
url  = "git@github.com:acme/mobile.git"

[[repo]]
name = "infra"
url  = "git@github.com:acme/infra.git"

[toolchain]
mise = "mise.toml"                 # copied to <client>/mise.toml, so it applies to every repo below

[claude]
instructions = "CLAUDE.md"         # copied to <client>/CLAUDE.md
settings     = "claude/settings.json"
skills       = "claude/skills"

[claude.mcp.linear]
type = "http"
url  = "https://mcp.linear.app/mcp"

[tools]
isolate = ["aws", "gh"]            # these stay inside the workspace even if a member shares them elsewhere

[network]
mode  = "enforce"
allow = ["api.stripe.com", "*.acme.com", "git.acme.com:22", "mise.jdx.dev", "registry.npmjs.org"]
deny  = ["pypi.org"]

[secret.STRIPE_API_KEY]
ref   = "op://acme-airlock/Stripe test/credential"
level = "allow"
hosts = ["api.stripe.com"]

[secret.STRIPE_LIVE_KEY]
ref   = "op://acme-airlock/Stripe live/credential"
level = "approve"
hosts = ["api.stripe.com"]

[secret.NGROK_AUTHTOKEN]
ref   = "op://acme-airlock/ngrok/credential"
level = "allow"
```

## Reference

TOML, a strict subset: tables, arrays of tables, strings, arrays of strings, integers, booleans. No dates, no inline tables except where shown, no dotted keys outside `claude.mcp.<name>` and `secret.<NAME>`. **An unknown key is an error**, so an older airlock refuses a newer manifest instead of half applying it.

| Key | Meaning |
|---|---|
| `version` | `1`. Required. |
| `client` | must equal the client's name in airlock; protects against applying the wrong manifest. |
| `git.email_domain` | the domain `airlock setup` suggests for the git email; a different one gets a warning, not a refusal. |
| `[[repo]]` | `name` (folder under `repos/`, `[a-z0-9._-]`), `url` (SSH or HTTPS), optional `branch`, optional `setup`: commands run in that repository after the first clone, inside the sandbox. |
| `toolchain.mise` | a `mise.toml` copied to the client root, where mise finds it from every repository below. Installing tools is mise's job, not airlock's; a repository's own `mise.toml` still wins for that repository. |
| `claude.instructions` | copied to `<client>/CLAUDE.md`. Claude Code reads `CLAUDE.md` from the working directory and the directories above it, so the text applies in every repository, next to the repository's own `CLAUDE.md`. The member's own `claude/CLAUDE.md` (user level) stays theirs. |
| `claude.settings` | merged into the workspace's user settings (`.airlock/claude/settings.json`): keys from the manifest win, the member's other keys stay. Project settings are only read from the working directory, so the user level is the one place that covers every repository. |
| `claude.skills` | each folder is copied to `.airlock/claude/skills/<name>`; a member's own skill of the same name is kept and the manifest's is skipped with a warning. |
| `claude.mcp.<name>` | an MCP server at user scope. `type` is `http` or `stdio`; `http` needs `url`, `stdio` needs `command` and may have `args`. Its host must be allowed in `network` or by the defaults. |
| `tools.isolate` | tools from `share/tools.conf` that stay isolated in this client whatever the member's defaults say. |
| `network.mode` | the least strict mode members may run: `off` < `log` < `ask` < `enforce`. A member may choose a stricter one. |
| `network.allow`, `network.deny` | the same host syntax as `airlock net allow` / `deny`. A deny wins over every allow, the member's included. |
| `secret.<NAME>` | `NAME` is an environment variable name (`[A-Z_][A-Z0-9_]*`). `ref` is a 1Password reference in the client's vault (see below); plain values are not allowed, the file is in git. `level` is `allow`, `approve` or `deny`. `hosts`: where the value may be sent; used by the broker from stage 2, checked and shown already. |

## What a manifest may change

The manifest comes from a repository many people (and their agents) can push to. So it may **narrow** what a workspace can do on its own, but it may only **widen** it with the member's confirmation, and some things it cannot touch at all.

| | Manifest may | Needs the member's confirmation | Never from the manifest |
|---|---|---|---|
| Filesystem | | | `allow-read`, sharing a tool (`airlock share`) |
| Tools | isolate | | share, share read-only |
| Network | deny, a stricter mode | allow, a less strict mode than the member's current one | local ports, sockets |
| Secrets | | every name, reference and level | a reference outside the client's vault, a plain value |
| Claude Code | | instructions, settings, skills, MCP servers | |
| Repositories | | clone URLs, setup commands | |

**The client's vault.** With a member's personal 1Password login, `op` can read every vault that member can open, other clients' included. A manifest could therefore point at `op://other-client/...`. To prevent that, the 1Password vault of a client is recorded on the member's Mac when the manifest is first applied (`airlock new acme --from …` asks: "secrets of acme come from the 1Password vault 'acme-airlock'?"), in `~/.config/airlock/state/acme.vault`, outside the workspace. A reference to any other vault is refused. On the server the service account can open only that one vault anyway.

**Levels on the Mac.** Until the broker (stage 2) and approvals (stage 6) exist: `allow` is passed to the workspace as today through `secrets.env`; `approve` and `deny` are not passed, and the banner lists them as not available here. Nothing about a level is decided inside the workspace.

## Applying it

**First time.**

```
airlock new acme --from git@github.com:acme/setup.git
```

1. Creates the volume and runs `airlock setup` (git identity with `email_domain`, SSH key, `gh` and Claude logins), since cloning needs the key.
2. Clones the setup repository into `repos/setup`, inside the sandbox.
3. Reads the manifest (see [Reading it safely](#reading-it-safely)), asks for the client's 1Password vault, shows everything that needs confirmation in one list, and asks once.
4. Writes what airlock acts on outside the sandbox: `.airlock/network.manifest`, `.airlock/secrets.manifest.env`, the tool isolations. These sit next to the member's own `network` and `secrets.env`, which stay theirs; `airlock-proxy` reads defaults, then the manifest's list, then the member's, and a deny anywhere wins.
5. Inside the sandbox: copies `CLAUDE.md`, `mise.toml` and skills, merges settings and MCP servers, clones the repositories, runs their `setup` commands.
6. Records the manifest's hash as trusted, like the control files (`control_trust`).

**Later.** The setup repository is pulled like any other (`al pull` in the workspace). On the next start airlock reads the manifest again; if its hash differs from the trusted one, it shows what changed, as it does for control files today, and asks. Without a terminal the start is refused, as now. Repositories added later are cloned; repositories removed from the manifest are left alone and listed, never deleted. `setup` commands run only after the first clone of their repository.

**Narrowing without asking.** A change that only narrows (a new deny, a stricter mode, a new isolated tool, a secret removed) is applied on the next start without a question, and the banner says so.

## Reading it safely

The setup repository is repository content like any other: links, odd file names and a crafted manifest are possible. The host never reads it directly (the same rule as for the repository scan, F7).

- `airlock-proxy manifest <dir>` parses the manifest **inside the sandbox** and prints a normalized line format, one item per line (`repo`, `net`, `secret`, `tool`, `file`, …). It is the existing binary: Go, standard library only, so the TOML subset is parsed by our own small parser, with tests.
- The host reads only that output and validates every line again: names, hosts, `op://` references and their vault, levels, modes. Anything it does not recognize stops the apply.
- Copying files (`CLAUDE.md`, `mise.toml`, skills) and merging the Claude settings happen inside the sandbox; source and target are both on the client volume. A path in the manifest that leaves the setup repository, or a file that is a link, is refused.
- `mise.toml` is copied, but mise asks before it trusts a new config file; airlock does not answer that for the member.

What the agent in a workspace can do with this: change `repos/setup/airlock.toml` locally (the next start shows the change to the member, as with control files), or push a change to the setup repository (then every member sees it on their next start; branch protection on that repository is the team's line of defence). It cannot apply a manifest itself, and it cannot widen anything without a person confirming outside the workspace.

## Commands

| Command | What it does |
|---|---|
| `airlock new <client> --from <git url>` | new workspace from a manifest |
| `airlock manifest <client>` | the manifest in effect: where it comes from, its hash, what it set, what is pending |
| `airlock manifest <client> apply` | read and apply now, instead of at the next start |
| `airlock manifest <client> check <dir>` | check a manifest without applying it, e.g. in the setup repository's CI |
| `al manifest` (inside) | read only: what the manifest set, which secrets are not available here and why |

## Tests

Stage 1 is done when these pass, `tests/integration.zsh` on the macOS runner and Go tests for the parser:

- A manifest with an unknown key, a wrong `version` or a wrong `client` changes nothing.
- A secret reference outside the recorded vault is refused; a plain value is refused.
- A manifest change that widens (an allow, a secret, an MCP server, a repository) does not take effect without confirmation; a narrowing one does.
- A manifest cannot share a tool, add a read path, a local port or a socket.
- `approve` and `deny` secrets are not in the workspace's environment.
- Files copied from the setup repository: a link or a path leaving it is refused; nothing is written outside the client volume.
- `.airlock/network.manifest` and `.airlock/secrets.manifest.env` are read-only inside the sandbox and part of the control sums.
- The parser: fuzz tests, and the same normalized output on macOS and Linux.

## Open questions

- **Several manifests per client**, e.g. a product team and a separate data team: one file with profiles, or one setup repository per team.
- **Pinning the setup repository** to a signed tag or commit instead of a branch, so a push alone changes nothing until someone moves the pin.
- **Claude Code permissions** (`permissions.allow` / `deny` in the settings): whether the manifest's deny entries should win over a member's allow, as network denies do.
- **Secrets that are files** (a service-account JSON, a kubeconfig) rather than environment variables.
