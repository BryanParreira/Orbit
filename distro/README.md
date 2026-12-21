# Orbit Linux (working name)

A small, quiet Debian-based Linux built to run best as a guest inside Orbit on Apple Silicon.
This folder is the build recipe. The plan lives in [docs/PLAN.md](docs/PLAN.md).

## Build the first ISO (arm64, UEFI)

On your Mac with Docker Desktop (or any arm64 Linux box):

```sh
cd distro
./build.sh
```

The ISO lands in `distro/out/`. Drag it onto the Orbit window and boot it.
First build takes roughly 20-40 minutes and a few GB of downloads.

Status: scaffold only. It has not been build-tested yet; expect to fix small things on the first run (see milestone M1).
