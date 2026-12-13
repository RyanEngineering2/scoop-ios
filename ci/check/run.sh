#!/bin/bash
# Builds the X lookup as a macOS tool and checks it. `run.sh --live` also asks X about a real post.
set -euo pipefail
cd "$(dirname "$0")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -o "$work/check" ../../Shared/Picture.swift ../../Shared/XPost.swift main.swift
"$work/check" "$@"
