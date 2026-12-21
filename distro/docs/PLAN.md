# Orbit Linux plan

## Goal
A tiny, polished Linux that feels made for Orbit: boots in seconds, matches Orbit's quiet look, and works with Orbit's features out of the box. Apple Silicon only to start, so everything is arm64 with UEFI boot.

## Base: Debian remix with live-build (recommended)
| Option | Verdict |
|---|---|
| **Debian + live-build** | Recommended. Real installer, huge package archive, stable, one config folder builds an ISO. Orbit already supports Debian guests. |
| Arch remix (archiso) | Fun but rolling release means more breakage and upkeep. ARM support is unofficial. |
| NixOS | Great for reproducibility, steep learning curve. Better as a later experiment. |
| Buildroot / Yocto | For appliances and embedded devices, not a desktop distro. |

## Design
- **Desktop:** GNOME with a light touch: dark by default, no hot corners, a dock, Inter and JetBrains Mono fonts. Closest to Orbit's native, uncluttered feel. (XFCE is the fallback if you want lighter.)
- **Look:** deep "space" navy and one accent color, matching Orbit's icon. Custom wallpaper, boot splash (Plymouth) and GDM login screen come in M3.
- **Branding:** name is a placeholder ("Orbit Linux"). Pick the final name before M3, since it appears in the installer and os-release.

## Features
1. Boots in Orbit with no setup: UEFI, virtio drivers, guest agent, clipboard and auto-resize (spice-vdagent).
2. Orbit shared folders auto-mounted at `/mnt/orbit` (virtiofs).
3. Rosetta helper to run x86-64 apps, set up in one click (M4).
4. Friendly installer (Calamares) and a live mode to try without installing.
5. Developer-ready: git, build tools, SSH on, optional nested KVM tools.
6. Snapshot-friendly: minimal background services so Orbit snapshots and suspend stay small and fast.
7. Later: first-run welcome app, Orbit template (one-click "Orbit Linux" in the new-machine screen).

## Testing builds inside Orbit
1. Build with `distro/build.sh`.
2. Drag `distro/out/orbit-linux-arm64.iso` onto Orbit, choose "Other Linux", Create.
3. Use a disposable session so every test starts clean.
4. Later: add an entry to `OSCatalog.swift` that downloads the latest release ISO from GitHub Releases, with a checksum.

## Milestones
- **M1 First boot:** this scaffold builds an ISO that boots to the GNOME live desktop in Orbit. Fix issues from the first real build.
- **M2 Installable:** Calamares installs to the VM disk and reboots cleanly.
- **M3 Identity:** final name, logo, wallpaper, boot splash, login screen, theme.
- **M4 Orbit integration:** shared folders, Rosetta helper, clipboard and resize verified, welcome app.
- **M5 Automation:** GitHub Actions builds the ISO on every tag and attaches it to a release with a checksum.
- **M6 Orbit catalog entry:** appears as a template in Orbit's new-machine screen.
- **M7 Public release:** website, docs, update story.
