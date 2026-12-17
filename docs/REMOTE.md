# airlock remote (plan)

Status: planning, nothing built yet. Decisions as of December 2026. Back to the [README](../README.md); the threat model this extends is in [SECURITY-PLAN.md](SECURITY-PLAN.md).

**Contents:** [Why](#why) · [Decisions](#decisions) · [Threat model](#threat-model) · [Parts](#parts) · [Vault keys and secrets](#vault-keys-and-secrets) · [Approvals](#approvals) · [Clients](#clients) · [Stages](#stages) · [Open questions](#open-questions)

## Why

A product with several repositories (say `acme` with `api`, `web`, `mobile`, `infra`) is set up a little differently by every team member: tool versions, Claude Code settings, MCP servers, skills, logins. Claude then behaves differently for each of them, and "works for me" applies to the agent as well.

airlock remote gives a team **one setup per client**, the same on every Mac and on a shared Linux server:

- an encrypted vault per client on the server, with all of the client's repositories,
- Claude Code (the only agent harness airlock supports) in a sandbox per client, reachable from a terminal, the Claude app or the airlock app,
- service credentials (AWS, Stripe, ngrok, deploy keys) held by a broker and never handed to the workspace,
- the first step towards **airlock factory**: agent jobs that run without anyone at a keyboard.

Researched alternatives (GitHub Codespaces, Coder, Daytona, E2B, Claude Code on the web) all separate by organization, project or repository, not by client; none of them combines self-hosting without a vendor's control plane, egress closed by default and a client as a hard boundary. Placeholder credentials swapped in by a proxy are common since autumn 2026, so the broker is a requirement, not the selling point.

## Decisions

| Topic | Decision |
|---|---|
| Who first | our own team; opening it to other teams comes later |
| Platform | Linux |
| Sandbox | bubblewrap + Landlock + seccomp, one network namespace per session whose only way out is the proxy |
| Vault | one LUKS2 image per client |
| Vault keys | bound to the server and the network: TPM and Tang via Clevis, plus an offline recovery key slot. No person has to be present |
| Service credentials | a 1Password service account per client vault (read only); its token sealed with the TPM (`systemd-creds`) |
| Critical credentials | released per use after an approval from a phone (push + passkey) |
| Identity | git, `gh` and the Claude login belong to the person; service credentials are central in the broker |
| Setup | a manifest per client, kept in git: [MANIFEST.md](MANIFEST.md) |
| Clients | server API first; a Flutter app for approvals and overview; the Claude conversation through Claude's Remote Control |
| Language | the server is Go, next to `proxy/`; the Mac CLI stays zsh |

## Threat model

The four goals of [SECURITY-PLAN.md](SECURITY-PLAN.md) stay. A shared server adds:

5. A person reaches only the clients they are allowed to.
6. A person, and an agent in their session, can **use** central credentials but cannot **take them along**.
7. What was done can be traced to a person: who, which client, which command, which credential, which approval.
8. A copied disk image, backup or snapshot, or a server taken out of its network, does not open a vault.

Not in scope, said plainly: root on the running server sees every open vault. Encryption at rest does not help there; isolation, the broker, approvals and the audit log do. Vaults are therefore opened on demand and closed again after idle time, like the auto-lock on the Mac.

## Parts

| Part | What it does |
|---|---|
| `airlock-server` | Go daemon: clients and members, vault open and close, sessions, jobs, audit log, API |
| sandbox backend | starts a session for a person in a client: bubblewrap, Landlock, seccomp, network namespace, the client's home |
| `airlock-proxy` | the existing proxy: host allowlist per client, plus the broker that inserts credentials |
| vault | LUKS2 image per client, opened through Clevis (TPM + Tang) |
| approvals | push to the phone, confirmed with a passkey; releases one credential once or for a time |
| clients | CLI (`airlock remote acme`), Flutter app, Mac menu bar app, Claude app via Remote Control |

## Vault keys and secrets

There are two kinds of secrets, kept in different places.

**Vault keys.** LUKS2 already separates the volume key (encrypts the image) from key slots (each releases the volume key). airlock uses:

- a Clevis slot that needs **both** the server's TPM and a reachable Tang server (`sss` with threshold 2). Tang runs on a second, small machine elsewhere; it stores no secrets.
- a recovery slot with a passphrase kept offline in 1Password.

A copied image lacks the TPM; a stolen server lacks Tang. No one has to be at a keyboard, so jobs can run at night.

**Service credentials.** One 1Password vault per client (`acme-airlock`), read by a service account limited to that vault. The team keeps and rotates the credentials in 1Password as today. The server reads them into the broker only; the workspace sees placeholders.

The broker must do more than the proxies of other products, which only replace HTTPS headers:

- refuse the request when it cannot insert the value (fail closed),
- insert only towards the host the credential is bound to,
- sign requests where a header is not enough (AWS SigV4),
- cover git over SSH and deploy keys.

## Approvals

Each credential in the manifest has a level:

| Level | Example | Behaviour |
|---|---|---|
| `allow` | Stripe test key, ngrok | always inserted |
| `approve` | Stripe live key, AWS production, deploy key | push to the phone; the passkey confirms; valid once or for a set time |
| `deny` | root credentials | never in a session |

The approval runs outside the workspace, as the `ask` mode of `airlock net` already does: the agent can never answer it. An approval is a passkey signature over the request (client, credential, host, command, expiry), verified by the server, not a plain "yes" request; whoever reads or takes over the push channel cannot approve anything. Factory jobs run with `allow`; a job that needs `approve` waits for a person.

First version: push through ntfy or Slack, a link to an approval page served over the tailnet with HTTPS, passkey from the phone's password manager. Then the same inside the Flutter app.

## Clients

- **Claude conversation:** Claude's Remote Control (`claude remote-control`) runs headless in the session; the Claude app on the phone picks it up. To check in the spike: that it works through the proxy and inside the sandbox.
- **Terminal:** `airlock remote acme` attaches to a tmux session over SSH.
- **Flutter app** (iOS, Android, macOS): v1 approvals and overview (clients, open vaults, sessions, jobs, pending approvals); v2 terminal and manifest changes. Keys for approvals live in the Secure Enclave or Keystore.
- **Mac menu bar app:** shows the server's state next to the local workspaces.

## Stages

Each stage is useful on its own and comes with tests, like the steps in SECURITY-PLAN.md.

1. **Manifest** (Mac first, spec in [MANIFEST.md](MANIFEST.md)). One file per client in its own repository: repositories, toolchain (refers to `mise.toml`, the versions the CI uses), Claude Code instructions, settings, MCP servers and skills, network allowlist, credential names with their level, setup commands. `airlock new acme --from <repo>` builds a workspace from it; changes are shown and confirmed like control files today (`control_trust`). Toolchains themselves are not airlock's job.
2. **Broker** (Mac first). Placeholders and insertion in `airlock-proxy`, fail closed, SigV4, levels `allow` and `deny`. Closes the gap that an agent can read the tokens from `secrets.env` today.
3. **Linux spike.** The sandbox backend on a Linux runner; the `expect` checks of `tests/integration.zsh` that apply to Linux pass there. LUKS with Clevis (TPM + Tang) on a VM. Claude Remote Control through the proxy.
4. **Server for one person.** `airlock-server`, one client, SSH attach with tmux, vault opened on demand and closed when idle, audit log.
5. **Team.** Members and their clients, one session per person in a shared vault, separate homes, identity per person.
6. **Approvals.** Level `approve`, push with ntfy or Slack, passkey page; then the Flutter app v1.
7. **Factory.** Jobs without a person (`airlock-server run acme -- claude -p …`), started by an issue, a schedule or a webhook, limited to `allow` credentials unless someone approves.

## Open questions

- **Access to the server:** Tailscale with an identity provider and ACLs per group, or SSH with an own CA issuing short-lived certificates. Either way no open ports and no `authorized_keys` to maintain by hand.
- **Who manages members:** a file in the server's config, a GitHub team per client, or the identity provider's groups.
- **Where Tang runs** and what happens when it is unreachable (recovery slot, a second Tang server).
- **Claude login on the server:** per person (Team or Enterprise seats) or an API key; shared consumer logins are not allowed by the consumer terms.
- **Remote Control:** whether it can be tied to a session that already runs in the sandbox, and what it needs from the network allowlist.

## Ideas (not planned)

- A native app with approval keys in the Secure Enclave independent of any password manager, live activities for running jobs.
- An own key service (e.g. OpenBao transit with OIDC) as a second unlock path for teams with central IT.
- Opening airlock remote to other teams: installation, updates and support for servers we do not run.
