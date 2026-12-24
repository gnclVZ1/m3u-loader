#!/bin/zsh
# Runs the checks in Tests with Apple's Command Line Tools alone. Usage: ./test.sh
set -e
cd "${0:A:h}"
mkdir -p build
xcrun swiftc -O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos13.0 \
  Sources/{Models,Fetch,PlaylistParser,ServerLogin,ChannelIndex,Vault,Library,TransportStream,Pictures,Sound,Deinterlacer,LivePlayer}.swift Tests/Checks.swift -o build/checks
./build/checks Tests/clip.ts
