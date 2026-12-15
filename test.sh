#!/bin/sh
# Runs the tests. With only the Command Line Tools installed, SwiftPM needs to be told where
# the Swift Testing framework lives; with full Xcode a plain `swift test` is enough.
D=/Library/Developer/CommandLineTools/Library/Developer
if xcode-select -p | grep -q CommandLineTools; then
  exec swift test -Xswiftc -F -Xswiftc "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib" "$@"
fi
exec swift test "$@"
