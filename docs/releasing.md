# Releasing

For maintainers. Checks, architecture and working rules are in [CLAUDE.md](../CLAUDE.md), planned work in [ROADMAP.md](ROADMAP.md). Back to the [README](../README.md).

## Release workflow

1. Bump `AIRLOCK_VERSION` in `bin/airlock`, commit, push `main`.
2. `scripts/release`: tags the commit, waits for CI to build the package (published as a pre-release), checks that every file in it is identical to the tagged commit, signs it through the 1Password SSH agent (Touch ID), uploads `airlock.tar.gz.sig` and marks the release as latest. Until that last step no installer picks the release up.

The private key never reaches GitHub. One-time setup: `scripts/set-release-key` writes the public key (from 1Password item `airlock-signing-key`) into the repo. Pull requests and pushes run the tests without publishing.

## Developer ID signature of airlock-proxy (optional)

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
