#!/bin/bash
# Builds the X and pixiv lookups as a macOS tool and checks them. `run.sh --live` also asks both sites about a real post.
set -euo pipefail
cd "$(dirname "$0")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -o "$work/check" ../../Shared/Picture.swift ../../Shared/XPost.swift ../../Shared/PixivWork.swift main.swift
"$work/check" "$@"
