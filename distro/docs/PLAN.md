# Hodor plan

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
- **Branding:** name is Hodor. It appears in the installer, os-release and boot splash.

## Features
1. Boots in Orbit with no setup: UEFI, virtio drivers, guest agent, clipboard and auto-resize (spice-vdagent).
2. Orbit shared folders auto-mounted at `/mnt/hodor` (virtiofs).
3. Rosetta helper to run x86-64 apps, set up in one click (M4).
4. Friendly installer (Calamares) and a live mode to try without installing.
5. Developer-ready: git, build tools, SSH on, optional nested KVM tools.
6. Snapshot-friendly: minimal background services so Orbit snapshots and suspend stay small and fast.
7. Later: first-run welcome app, Orbit template (one-click "Hodor" in the new-machine screen).

## Visual identity: the Gate
Original art, drawn in code (`distro/art/make_art.py`) so it stays small and easy to restyle: a stone archway, iron-banded oak doors, two torches. Run `python3 -I distro/art/make_art.py out/` to regenerate.
- **Palette:** stone `#14161b`, iron `#3a3f4a`, oak `#3a261a`, torch glow `#ffb347`, ember `#ff7c1f`, parchment text `#e8e2d6`. (Replaces the earlier navy.)
- **Boot:** the gate opens as boot progresses (Plymouth theme, 24 frames), light spills out when the desktop is ready.
- **Login screen:** gate logo and the line "Hold the door."
- **Wallpaper:** the half-open gate with torch glow.
- **Sounds:** a low gate thud on login and a soft horn note on completion. These are placeholder synthesized sounds, to be replaced by designed audio.

## Signature touches (castle names for real features)
| Feature | Hodor name | What it does |
|---|---|---|
| Snapshot rewind | **Return to the Keep** | One click restores the last Orbit snapshot. |
| Disposable session | **The Training Yard** | Boot where nothing is kept. |
| Shared Mac folders | **The Courtyard** | `/mnt/hodor`, pinned in the file manager. |
| Rosetta for Intel apps | **Envoys** | Run x86-64 apps; one-click setup. |
| Lock screen | **Hold the door** | Locking shows the closed gate; unlocking opens it. |
| Welcome tour | **Five stops** | Gate, Courtyard, the halls, the Keep, the Training Yard. |
Tone rule: names are light and optional, never in the way. Every feature also keeps its plain name in tooltips so nobody has to learn lore to use it.
Originality rule: no show sigils, house names, quotes or imagery. The only nod is the phrase "hold the door", which is the distro's name.

## Setup and navigation (the first 10 minutes)
**Install in under 3 minutes.** Calamares installer with Hodor branding (navy sidebar, short slideshow). Only four questions: language, keyboard, user, disk. In a VM the disk choice is "use the whole disk" by default, since Orbit disks are already separate. No partition editor unless you ask.

**First run.** A skippable four-card welcome (`hodor-welcome`, GTK4 + libadwaita) that shows once: shared Mac folders, how to move around, Rewind, and what's included. It writes a flag file so it never returns.

**Navigation, one calm layout.**
- Bottom dock that hides when a window needs space (dash-to-dock), shows running apps and previews.
- `Super+Space` opens one search for apps, files and settings. No hot corners.
- Four workspaces, `Super+Left/Right` to switch, `Super+Shift+Left/Right` to carry a window along. Edge tiling on.
- Mac-friendly keys: `Super+Q` closes, `Super+Return` opens a terminal. Natural scrolling and tap to click are on.
- Close, minimize and maximize on the left like macOS, so it feels familiar to Mac users.
- Tray icons supported, subtle blur on panels (blur-my-shell).
- App grid auto-grouped into two folders, Utilities and Develop.

**Settings.** GNOME Settings stays, with one addition planned in M4: a "Hodor" panel for Orbit features (shared folders, Rewind, Rosetta).

Scaffolded in this PR: `01-hodor-navigation` dconf defaults, `hodor-welcome` app and autostart, Calamares branding. Not yet done: logo and wallpaper artwork, Calamares module tuning (4-question flow), the Settings panel.

## What makes it special (the "why would anyone love this" list)
Hodor is the first distro designed to live inside a VM manager, not on bare metal. That is the whole identity.
- **Instant everything.** Image tuned for Orbit's suspend and snapshots: tiny memory footprint, no update nag mid-session, wakes in under a second.
- **Time Machine for the OS.** A "Rewind" button in the desktop that asks Orbit to take or restore a snapshot. Try risky things, undo in one click. Needs a small Orbit-to-guest channel (new work on the Orbit side, M4).
- **Disposable by default.** A "Playground" mode that boots as an Orbit disposable session: nothing persists, perfect for trying software.
- **Mac and Linux feel like one.** Mac folders appear in the file manager as first-class places, Mac clipboard and drag-and-drop just work, Retina text sizing is correct on first boot.
- **Runs your Intel apps.** One-click Rosetta setup so x86-64 Linux programs run at near-native speed.
- **A real design identity.** A single signature look: deep space-navy, soft glow accent, subtle motion on the boot splash and lock screen, an orbit-ring logo that animates as the system boots. Fonts, icons, cursor and sounds all designed together so it feels crafted, not remixed.
- **Welcome that teaches.** A 60 second first-run tour: shared folders, Rewind, Playground, Rosetta.
- **Fleet-aware (later).** Spin up sibling Hodor machines (dev box, test box) from the desktop, using Orbit's fast clones.
- **Fast by design.** Target: cold boot to desktop under 10 seconds in Orbit, ISO under 2 GB, idle RAM under 700 MB.

## Testing builds inside Orbit
1. Build with `distro/build.sh`.
2. Drag `distro/out/hodor-arm64.iso` onto Orbit, choose "Other Linux", Create.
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
