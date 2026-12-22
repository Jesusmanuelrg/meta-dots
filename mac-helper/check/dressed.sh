#!/bin/sh
# Draws made-up characters, plain and dressed, and checks what the helper takes of each. Needs no app and captures nothing.
# Usage: bun run dressed [file for the looks, as JSON]
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -O $(find "$here/../Sources/mac-helper" -name '*.swift' ! -name main.swift) "$here/dressed/main.swift" -o "$out/dressed"
"$out/dressed" "$@"
