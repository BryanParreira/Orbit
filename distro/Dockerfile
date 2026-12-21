FROM debian:trixie
RUN apt-get update && apt-get install -y --no-install-recommends \
    live-build debootstrap squashfs-tools xorriso grub-efi-arm64-bin grub-common \
    mtools dosfstools ca-certificates gnupg && rm -rf /var/lib/apt/lists/*
WORKDIR /build
