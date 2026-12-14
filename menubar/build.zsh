#!/bin/zsh
# Build the airlock menu bar app (menubar/*.swift) into an app bundle, for both
# Mac architectures, signed ad hoc.
#   zsh menubar/build.zsh [--pinned] <output dir>   -> <output dir>/airlock.app
# --pinned builds with the Xcode version named in menubar/xcode, as the release
# workflow does: scripts/release builds again with it and compares the code
# before it signs the package, so the same source must give the same program.
# (Swift output depends on compiler and SDK, nothing else: same Xcode, same
# bytes, wherever the source lies.) Without --pinned: whatever Xcode or Command
# Line Tools are selected, for trying it out in a checkout.
# Works in a folder inside the output dir, not in $TMPDIR: every workspace can
# write there, and what is built here runs outside the sandbox.
emulate -L zsh; setopt err_exit pipe_fail
src=${0:A:h}
pinned=
[[ ${1:-} == --pinned ]] && { pinned=1; shift }
out=${1:?usage: build.zsh [--pinned] <output dir>}
[[ $out == /* ]] || out=$PWD/$out
if [[ -n $pinned ]]; then
  want=$(<$src/xcode); want=${want//[[:space:]]/}
  dev=
  for x in /Applications/Xcode*.app(N); do
    [[ $("$x/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | head -1) == "Xcode $want" ]] && { dev=$x/Contents/Developer; break }
  done
  [[ -n $dev ]] || { print -ru2 -- "build-menubar: needs Xcode $want (menubar/xcode) in /Applications, found: $(for x in /Applications/Xcode*.app(N); do "$x/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | head -1; done | tr '\n' ' ')"; exit 1 }
  export DEVELOPER_DIR=$dev
fi
xcrun --sdk macosx -f swiftc >/dev/null 2>&1 || { print -ru2 -- "build-menubar: needs Xcode or the Command Line Tools (xcode-select --install)"; exit 1 }
version=$(sed -n 's/^AIRLOCK_VERSION=//p' $src/../bin/airlock)
[[ $version == <->.<->.<-> ]] || version=0.0.0
mkdir -p $out
tmp=$(mktemp -d $out/.airlock-build.XXXXXX); trap 'rm -rf -- $tmp' EXIT
chmod 700 $tmp
export TMPDIR=$tmp/   # swiftc's intermediate files too
app=$tmp/airlock.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp $src/AppIcon.icns $app/Contents/Resources/AppIcon.icns   # from make-icon, committed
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
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>airlock opens a terminal window for the workspace you choose.</string>
</dict>
</plist>
PLIST
codesign --force --sign - --identifier io.8up.airlock.menubar $app 2>/dev/null
codesign --verify --strict $app
rm -rf -- $out/airlock.app
mv $app $out/airlock.app
print -r -- "build-menubar: $out/airlock.app (${$(xcrun --sdk macosx swiftc --version 2>&1 | head -1)#*Apple })"
