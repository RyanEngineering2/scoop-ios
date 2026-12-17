#!/bin/bash
# Builds the X and pixiv lookups as a macOS tool and checks them. `run.sh --live` also asks both sites about
# real posts and downloads a short video.
set -euo pipefail
cd "$(dirname "$0")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -o "$work/check" ../../Shared/Animation.swift ../../Shared/Picture.swift ../../Shared/XPost.swift ../../Shared/PixivWork.swift \
  ../../Shared/PictureSaver.swift ../../Shared/FilesFolder.swift main.swift
"$work/check" "$@"
