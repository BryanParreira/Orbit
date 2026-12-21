#!/usr/bin/env bash
# Builds the Hodor ISO inside a privileged arm64 Debian container.
set -euo pipefail
cd "$(dirname "$0")"
docker build -t hodor-builder .
mkdir -p out
docker run --rm --privileged -v "$PWD":/src hodor-builder bash -c '
  set -e
  rm -rf /build/* && cp -a /src/auto /src/config /build/ && cd /build
  chmod +x auto/* config/hooks/live/*.chroot 2>/dev/null || true
  lb clean --purge || true
  lb config
  lb build
  cp -v /build/*.iso /src/out/hodor-arm64.iso
'
