# linux-setup-scripts

> **If you are reading this on Forgejo, you cannot commit or do anything here, as these repositories are mirrors. Go to [https://github.com/Reedman27/linux-setup-scripts](https://github.com/Reedman27/linux-setup-scripts) instead.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Shell: bash](https://img.shields.io/badge/shell-bash-4EAA25?logo=gnubash&logoColor=white)
![Distros](https://img.shields.io/badge/distros-Ubuntu%20%C2%B7%20Pop!__OS%20%C2%B7%20Vanilla%20OS%20%C2%B7%20EndeavourOS-orange)

**linux-setup-scripts take a fresh install to an actually usable workstation**
without manually clicking through installers for an hour. They're idempotent
too, so you can just run them again if something breaks halfway through: they
won't double-install stuff or freak out.

| | |
|---|---|
| **Run it** | [How to run](#how-to-run): clone, `chmod +x`, run the script for your distro |
| **Know what you get** | [Scripts](#scripts) · [What they install](#what-they-install) |
| **Know the quirks** | [Stuff worth knowing](#stuff-worth-knowing) |

---

## Scripts

| Script | For | Notes |
|---|---|---|
| `ubuntu_setup_system.sh` | Ubuntu 25.10+ / 26.04 LTS+ and Ubuntu flavours | Removes Snap completely and pins it so it can't sneak back in, while guarding GNOME so `autoremove` can't take it out as collateral damage |
| `popos_setup_system.sh` | Pop!_OS 22.04+, including COSMIC releases | Same setup, tuned for Pop!_OS/COSMIC: handles both GRUB and systemd-boot, and adds a COSMIC-inspired Alacritty theme |
| `vanillaos_setup_system.sh` | Vanilla OS 3.x "Reunion"+ | Built for Vanilla's immutable host: CLI tools go into the VSO subsystem, Tailscale is queued onto the host with `abroot`, and Steam comes from Flatpak |
| `endeavouros_setup_system.sh` | EndeavourOS | pacman plus the `paru` AUR helper (installed for you), enables `multilib` for Steam, handles GRUB and systemd-boot |

## What they install

| | Ubuntu | Pop!_OS | Vanilla OS | EndeavourOS |
|---|---|---|---|---|
| **Shell** | zsh as default shell + Oh My Zsh + plugins | same | same | same |
| **CLI tools** | git, neovim, alacritty, btop, fastfetch, zip, unzip | same | same (in VSO) | same |
| **Browser** | Waterfox (Flatpak) | Waterfox (Flatpak) | Waterfox (Flatpak) | Waterfox (`waterfox-bin`, AUR) |
| **Discord** | official `.deb` | official `.deb` | official `.deb` (in VSO) | `discord` (pacman) |
| **Steam** | `steam-installer` (apt, i386 enabled) | same | Flatpak | `steam` (multilib) |
| **Tailscale** | official apt repo | official apt repo | official repo on the host via `abroot` | `tailscale` (pacman) |
| **Cider** | Cider's apt repo, if reachable | same | same | `cider-bin` (AUR) |
| **Desktop apps** | Rhythmbox, Calculator, Disks, System Monitor, Kid3 | same | Kid3 (the rest ship with Vanilla) | same as Ubuntu |
| **Dual-boot** | enables os-prober in GRUB | GRUB or systemd-boot check | – | GRUB or systemd-boot check |

Every script also installs:

- **Flatpaks** (user scope): Nheko, Aonsoku, Extension Manager, GNOME Tweaks, OpenBubbles, Proton VPN, Bottles, VSCodium, Greenlight, LRCGET, Geary, LibreOffice, LocalSend, Thunderbird, VLC and Sober, plus AppImageLauncher
- **LibrePods** (AirPods support): the latest AppImage from GitHub into `~/.local/bin`, with libfuse2 so AppImages run
- **The shared [`.zshrc`](.zshrc)** from this repo (your old one is backed up first): Oh My Zsh with autosuggestions, syntax highlighting and completions, fastfetch on launch, and a Flatpak "user or system?" install picker

Cider needs a licence bought from [cider.sh](https://cider.sh) to actually run; the scripts only install the package.

## How to run

```bash
git clone https://github.com/Reedman27/linux-setup-scripts.git
cd linux-setup-scripts
chmod +x popos_setup_system.sh
./popos_setup_system.sh
```

Replace `popos_setup_system.sh` with the script for your distro.

Run it as yourself, not root: the scripts handle `sudo` prompts themselves and
refuse to run as `sudo ./script.sh`. Each script also checks `/etc/os-release`
and refuses to run on the wrong distro.

Every run writes a timestamped log to `/tmp/`, prints a pass/fail list of what
got installed at the end, and asks whether to reboot.

## Stuff worth knowing

* **fastfetch** isn't available on every Ubuntu/Pop!_OS base, so the scripts check if it's already available first and only fall back to the maintainer PPA if needed. it's installed separately too, so if fastfetch has a repo problem it can't drag the rest of your packages down with it
* **Pop!_OS gets a COSMIC-inspired Alacritty theme** — dark purple/indigo with transparency and a blur request. blur depends on compositor support, so worst case you just get transparency. existing configs get backed up first
* **cider's apt repo can be flaky**, so the scripts check that it's actually reachable before touching it. if it's down, just grab the AppImage instead
* **librepods uses a GitHub pre-release**, so the script checks the release list instead of using `/releases/latest`, since GitHub skips pre-releases there
* **EndeavourOS needs an AUR helper** for Waterfox and Cider, so the script installs `paru-bin` (prebuilt, no Rust compile) if it's missing
* **separate scripts because distro packaging is different** — Ubuntu/Pop!_OS can mostly use apt directly, Vanilla OS uses VSO and leans harder on flatpak, and EndeavourOS is pacman + AUR. one mega-script would've just been distro-specific spaghetti

---

## Contributing

Bug reports, new distro scripts and pull requests are welcome. Keep scripts
idempotent and safe to re-run, and test on a fresh install (a VM is fine)
before sending a PR.

## Bugs and support

- **Found a bug or have an idea?** [Open an issue](https://github.com/Reedman27/linux-setup-scripts/issues).
- linux-setup-scripts is a personal project maintained in spare time. Help is best-effort
  and there's no support SLA.

## Project status

The scripts are maintained as the distros change. Third-party repos (Cider,
librepods pre-releases, PPAs) can break without warning; the scripts check
before relying on them, and every run writes a timestamped log to `/tmp/` with
a pass/fail list at the end.

Why it exists: setting up a new Linux install should take one script, not an
hour of copying commands from twelve different tabs.

## License and credits

linux-setup-scripts is released under the [MIT License](LICENSE). © 2026
Reedman27. Installed software keeps its own license.
