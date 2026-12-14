#!/bin/zsh
# Build the airlock menu bar app (menubar/*.swift) into an app bundle, for both
# Mac architectures, signed ad hoc. `airlock menubar install` runs this on the
# user's Mac: a locally built app carries no quarantine flag, so it needs no
# Developer ID signature or notarization.
#   zsh menubar/build.zsh <output dir>   -> <output dir>/airlock.app
# Works in a folder inside the output dir, not in $TMPDIR: every workspace can
# write there, and what is built here runs outside the sandbox.
emulate -L zsh; setopt err_exit pipe_fail
src=${0:A:h}
out=${1:?usage: build.zsh <output dir>}
[[ $out == /* ]] || out=$PWD/$out
xcrun --sdk macosx -f swiftc >/dev/null 2>&1 || { print -ru2 -- "build-menubar: needs the Command Line Tools (xcode-select --install)"; exit 1 }
version=$(sed -n 's/^AIRLOCK_VERSION=//p' $src/../bin/airlock)
[[ $version == <->.<->.<-> ]] || version=0.0.0
mkdir -p $out
tmp=$(mktemp -d $out/.airlock-build.XXXXXX); trap 'rm -rf -- $tmp' EXIT
chmod 700 $tmp
export TMPDIR=$tmp/   # swiftc's intermediate files too
app=$tmp/airlock.app
mkdir -p $app/Contents/MacOS
for arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc -O -target $arch-apple-macos13 -module-name AirlockMenuBar \
    -o $tmp/airlock-menubar-$arch $src/Model.swift $src/main.swift
done
lipo -create -output $app/Contents/MacOS/airlock-menubar $tmp/airlock-menubar-{arm64,x86_64}
cat >$app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.8up.airlock.menubar</string>
  <key>CFBundleName</key><string>airlock</string>
  <key>CFBundleExecutable</key><string>airlock-menubar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - --identifier io.8up.airlock.menubar $app 2>/dev/null
codesign --verify --strict $app
rm -rf -- $out/airlock.app
mv $app $out/airlock.app
print -r -- "build-menubar: $out/airlock.app"
