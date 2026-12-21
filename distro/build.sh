#!/usr/bin/env bash
# Builds the Orbit Linux ISO inside a privileged arm64 Debian container.
set -euo pipefail
cd "$(dirname "$0")"
docker build -t orbit-linux-builder .
mkdir -p out
docker run --rm --privileged -v "$PWD":/src orbit-linux-builder bash -c '
  set -e
  rm -rf /build/* && cp -a /src/auto /src/config /build/ && cd /build
  chmod +x auto/* config/hooks/live/*.chroot 2>/dev/null || true
  lb clean --purge || true
  lb config
  lb build
  cp -v /build/*.iso /src/out/orbit-linux-arm64.iso
'
