#!/bin/zsh
# Tests for the menu bar app: the model (menubar/Model.swift) against fixed
# input, and that the whole app builds. Needs a Mac with the Command Line
# Tools; touches nothing outside a temp dir: zsh tests/menubar.zsh

emulate -L zsh
setopt pipe_fail err_exit
root=${0:A:h:h}
tmp=$(mktemp -d); trap 'rm -rf -- $tmp' EXIT
# top-level test code must live in a file named main.swift
cp $root/menubar/ModelTests.swift $tmp/main.swift
xcrun --sdk macosx swiftc -module-name ModelTests -o $tmp/model-tests $root/menubar/Model.swift $tmp/main.swift
$tmp/model-tests
zsh $root/menubar/build.zsh $tmp/out >/dev/null
[[ -x $tmp/out/airlock.app/Contents/MacOS/airlock-menubar ]] || { print "  FAIL  the app builds"; exit 1 }
lipo -archs $tmp/out/airlock.app/Contents/MacOS/airlock-menubar | grep -q 'x86_64 arm64\|arm64 x86_64' \
  && print "  ok    the app builds, for both architectures, signed ad hoc" \
  || { print "  FAIL  the app builds for both architectures"; exit 1 }
cmp -s $root/menubar/AppIcon.icns $tmp/out/airlock.app/Contents/Resources/AppIcon.icns \
  && /usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' $tmp/out/airlock.app/Contents/Info.plist | grep -qx AppIcon \
  && print "  ok    the app carries the committed icon" \
  || { print "  FAIL  the app carries the committed icon"; exit 1 }
