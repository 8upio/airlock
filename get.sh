#!/bin/zsh
# airlock one-line installer.
#
#   curl -fsSL https://github.com/8upio/airlock/releases/latest/download/get.sh | zsh
#
# Run it again to update. Falls back to the GitHub CLI (gh) if curl can't reach
# the release, e.g. for a private fork.
#
# Options (environment):
#   AIRLOCK_VERSION=v0.5.0   install a specific release (default: latest)
#   AIRLOCK_PREFIX=...       install dir (default: ~/.local/share/airlock)
#   AIRLOCK_BIN_DIR=...      where the airlock command goes (default: ~/.local/bin)
#   AIRLOCK_REPO=owner/name  (default: 8upio/airlock)

emulate -L zsh
setopt err_exit pipe_fail no_unset

repo=${AIRLOCK_REPO:-8upio/airlock}
want=${AIRLOCK_VERSION:-latest}
prefix=${AIRLOCK_PREFIX:-$HOME/.local/share/airlock}
bindir=${AIRLOCK_BIN_DIR:-$HOME/.local/bin}

# Public half of the release signing key (set by scripts/set-release-key).
RELEASE_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM82xMGij/TKQ7IhXnx4MwEdnK8h1ypxfJCTpWeP+6Oh"

say()  { print -r -- "airlock: $*" }
die()  { print -ru2 -- "airlock: $*"; exit 1 }

[[ $(uname -s) == Darwin ]] || die "airlock runs on macOS only"

# Not in $TMPDIR: airlock workspaces that are open during an update can write
# there and could swap the package between the checks and the install.
mkdir -p "$HOME/.cache/airlock" && chmod 700 "$HOME/.cache/airlock"
tmp=$(mktemp -d "$HOME/.cache/airlock/get.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# ---- download: curl, gh as fallback ----
if [[ $want == latest ]]; then base="https://github.com/$repo/releases/latest/download"
else base="https://github.com/$repo/releases/download/$want"; fi
say "downloading $want from github.com/$repo"
if ! { curl -fsSL "$base/airlock.tar.gz" -o "$tmp/airlock.tar.gz" &&
       curl -fsSL "$base/airlock.tar.gz.sha256" -o "$tmp/airlock.tar.gz.sha256" }; then
  command -v gh >/dev/null || die "download failed ($base)"
  say "curl failed, trying gh"
  rm -f "$tmp"/airlock.tar.gz*
  if [[ $want == latest ]]; then
    gh release download -R "$repo" -p airlock.tar.gz -p airlock.tar.gz.sha256 -D "$tmp"
  else
    gh release download "$want" -R "$repo" -p airlock.tar.gz -p airlock.tar.gz.sha256 -D "$tmp"
  fi
fi

# ---- verify ----
( cd "$tmp" && shasum -a 256 -c airlock.tar.gz.sha256 >/dev/null ) || die "checksum mismatch, aborting"

# ---- signature: signed with the airlock release key?
if [[ -n $RELEASE_KEY ]]; then
  if curl -fsSL "$base/airlock.tar.gz.sig" -o "$tmp/airlock.tar.gz.sig" 2>/dev/null; then
    print -r -- "release@airlock namespaces=\"airlock-release\" $RELEASE_KEY" >"$tmp/signers"
    ssh-keygen -Y verify -f "$tmp/signers" -I release@airlock -n airlock-release \
      -s "$tmp/airlock.tar.gz.sig" <"$tmp/airlock.tar.gz" &>/dev/null \
      || die "the signature does not match the airlock release key. Not installed."
    say "signature verified"
  elif [[ ${AIRLOCK_ALLOW_UNSIGNED:-0} == 1 ]]; then
    say "no release signature, continuing because AIRLOCK_ALLOW_UNSIGNED=1"
  else
    die "this release has no signature (yet). Not installed. Older releases: AIRLOCK_ALLOW_UNSIGNED=1"
  fi
fi

# ---- provenance: built by the release workflow of this repo? (needs gh, signed in)
if command -v gh >/dev/null && gh auth status &>/dev/null; then
  if gh attestation verify "$tmp/airlock.tar.gz" -R "$repo" &>/dev/null; then say "provenance verified (GitHub attestation)"
  elif [[ ${AIRLOCK_REQUIRE_ATTESTATION:-0} == 1 ]]; then die "no valid build attestation for this download"
  else say "no build attestation found (older release?), continuing on the checksum alone"; fi
fi

# ---- install side by side, switch the 'current' link ----
mkdir -p "$tmp/x"
tar -xzf "$tmp/airlock.tar.gz" -C "$tmp/x"
src=("$tmp"/x/airlock-*(N/))
(( ${#src} == 1 )) || die "unexpected archive layout"
version=$(<"${src[1]}/VERSION")
mkdir -p "$prefix" "$bindir" "$HOME/.config/airlock"
rm -rf "$prefix/$version"
mv "${src[1]}" "$prefix/$version"
ln -sfn "$prefix/$version" "$prefix/current"
ln -sf "$prefix/current/bin/airlock" "$bindir/airlock"
[[ -e $HOME/.config/airlock/config ]] || cp "$prefix/current/config.example" "$HOME/.config/airlock/config"
mkdir -p "$HOME/.local/share/zsh/site-functions"
ln -sf "$prefix/current/share/completions/_airlock" "$HOME/.local/share/zsh/site-functions/_airlock"

say "installed $version -> $bindir/airlock"
[[ :$PATH: == *:$bindir:* ]] || say "add $bindir to your PATH, e.g.: print 'path=($bindir \$path)' >> ~/.zshrc"
say "Raycast commands: $prefix/current/raycast, menu bar plugin (SwiftBar, xbar): $prefix/current/menubar"
say 'tab completion: add  fpath=(~/.local/share/zsh/site-functions $fpath)  before compinit in ~/.zshrc'
say "next: airlock doctor && airlock new <client>"
