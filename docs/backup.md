# Backup and recovery

Each volume has a random password nobody types. Without it nobody can open the volume, you included: keep a copy somewhere besides this Mac's keychain. Back to the [README](../README.md).

**Contents:** [Secret stores](#secret-stores) · [Recovery file and password manager backup](#recovery-file-and-password-manager-backup) · [1Password service account](#1password-service-account)

## Secret stores

`AIRLOCK_SECRETS` lists where the volume passwords are stored, one or more of:

| Store | What | Needs |
|---|---|---|
| `keychain` (default) | macOS login keychain of this Mac | nothing |
| `bw` | Bitwarden, item `airlock-<client>` | `bw` CLI, unlocked: `export BW_SESSION=$(bw unlock --raw)` |
| `op` | 1Password, vault `Airlock`, item `airlock-<client>` | `op` CLI |

Example: `AIRLOCK_SECRETS="keychain bw"`. New passwords go to every listed store; opening a volume reads the keychain first and falls back to the others.

## Recovery file and password manager backup

A keychain alone does not survive losing the Mac or its keychain. Two ways to have a copy elsewhere, combinable:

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

`airlock new` warns while a new workspace has no copy outside the keychain, and `airlock doctor` fails until every workspace has one. Re-run `airlock secret export` after adding clients. Back up the `.sparsebundle` files too (Time Machine is fine: they stay encrypted).

## 1Password service account

Create a vault (e.g. `Airlock`) yourself, then a dedicated service account for it (`op service-account create airlock --vault "Airlock:read_items,write_items"`; service accounts cannot be given more vaults later). Keep its token in the keychain and load it only in the airlock config:

```zsh
export OP_SERVICE_ACCOUNT_TOKEN=$(security find-generic-password -s airlock-op-token -w)
```

airlock never passes your own `OP_SERVICE_ACCOUNT_TOKEN`, `OP_SESSION_*`, `OP_CONNECT_*` or `BW_SESSION` into a workspace shell. A client-scoped token set on purpose in that client's `.airlock/secrets.env` (e.g. `OP_SERVICE_ACCOUNT_TOKEN=op://Private/acme-sa/credential`) does get through.
