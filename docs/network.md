# Network control

By default a workspace has the same network access as you. Set a network mode and that changes: the sandbox then allows outbound connections to one place only, a small proxy (`airlock-proxy`) that airlock starts outside the sandbox for each session, and the proxy decides by host name and port. `HTTPS_PROXY` and friends are set inside; `ssh`, `scp` and git over SSH go through it as well. Back to the [README](../README.md).

**Contents:** [Modes](#modes) · [Hosts, ports and sockets](#hosts-ports-and-sockets) · [Limits](#limits)

## Modes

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

**From log to enforce.** Mode `log` is meant for the first days, not to stay. Once 10 hosts that are not on the list have been recorded, or the log is 3 days old, the start banner and `airlock net` inside the workspace say so, with the count and the next step:

```
log mode: 14 unlisted hosts recorded in 4 days. Lock down, outside the sandbox: airlock net acme learn, then airlock net acme mode enforce
```

Hosts you have listed or denied since then, and those in the defaults, are not counted; once `learn` has gone through all of them, the note is gone.

**Mode ask.** `airlock open` opens a second window with `airlock net <client> watch`, where waiting connections are listed and you answer with one key. If no watch window is open, a macOS dialog asks instead (`AIRLOCK_NET_DIALOG=0` turns that off). The question never appears inside the workspace, where the agent could answer it.

**For every client.** `share/network.defaults` lists GitHub, the Claude API and the usual package registries. To change it, copy it to `~/.config/airlock/network.defaults`. `AIRLOCK_NET=log` in the config sets the mode for clients that have none of their own.

## Hosts, ports and sockets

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

Changes to the list apply to open shells at once; switching to or from `off` and local ports apply at the next start. Inside the workspace `airlock net` shows the list and what was refused, with the command that would allow it; changing the list works outside only.

**This Mac.** Other programs on your Mac listen on local ports: databases, dev servers of other clients. With a network mode a workspace reaches none of them, neither directly nor through the proxy, except the ports you list with `airlock net <client> port`. Servers the workspace starts itself can be reached from your browser as before.

**Sockets without a restart.** A socket you list is offered to shells of that client that are already running, within a second, as `<client>/.airlock/run/<file name>`. For Docker nothing else is needed: `DOCKER_HOST` points there in every workspace shell, so after `airlock net acme socket ~/.docker/run/docker.sock` a running `docker` or Claude Code session just works on the next try. For other programs point them at that path. This goes through a small relay outside the sandbox that forwards to exactly the listed paths. It only serves sockets below your home, outside the client volumes, and not behind a link: anywhere a workspace can write (`/tmp`, Homebrew's folders), a session that started earlier could have put a link under that name. Other sockets open with the next start or `airlock reload`; if that is Docker's socket, `DOCKER_HOST` then points at the listed path itself. That is also the case while any client has the `docker` tool shared read-write (`airlock share <client> docker`), since that workspace can write to `~/.docker`. Remember what the Docker socket means: a container can mount folders of your Mac.

**The log.** `<client>/.airlock/net.log`, inside the encrypted volume, one line per connection. At 4 MB it is moved to `net.log.1`, replacing the one before, so it never takes more than about 8 MB. `airlock net <client> log` and `learn` read both.

## Limits

- An allowed host can also receive data: a gist on github.com, a prompt to the Claude API, a package upload. A wildcard such as `*.amazonaws.com` allows every bucket there is. The list narrows where data can go; it does not inspect what goes there.
- The proxy does not open TLS. It sees host and port, nothing else.
- Programs that ignore the proxy variables and are not `ssh` cannot connect: raw database connections to other machines, UDP, ping. `.airlock/bin/airlock-proxy connect <host> <port>` gives such a program a pipe through the proxy, if it can use one.
- `open <url>` does not work inside: it would hand the address to your browser, which is not behind the proxy. Logins that want to open a browser print the URL instead; copy it.
- Other system services stay reachable until the strict profile (step 5 of the [security plan](SECURITY-PLAN.md)). A program that finds one willing to fetch a URL for it gets around the proxy.
- A proxy of your own (`HTTPS_PROXY` in `secrets.env`, a company proxy) is not chained yet.
- A per-host `ProxyCommand` or `ProxyJump` in the client's ssh config is replaced by the way through the proxy.

`airlock-proxy` is written in Go (`proxy/`, standard library only). Releases ship it built for both Mac architectures inside the signed package; `scripts/release` builds it again from the tagged source and signs only if the bytes match. In a checkout, `./install.sh` builds it when Go is installed (`scripts/build-proxy`).
