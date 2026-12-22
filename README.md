# linux-setup-scripts

> **If you are reading this on Forgejo, you cannot commit or do anything here, as these repositories are mirrors. Go to [https://github.com/Reedman27/linux-setup-scripts](https://github.com/Reedman27/linux-setup-scripts) instead.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Shell: bash](https://img.shields.io/badge/shell-bash-4EAA25?logo=gnubash&logoColor=white)
![Distros](https://img.shields.io/badge/distros-Ubuntu%20%C2%B7%20Pop!__OS%20%C2%B7%20Vanilla%20OS%20%C2%B7%20EndeavourOS%2FArch%20%C2%B7%20Fedora%20%C2%B7%20openSUSE%20%C2%B7%20Devuan-orange)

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
| `endeavouros_setup_system.sh` | EndeavourOS, plain Arch and other pacman-based installs (`arch_setup_system.sh` is the same script) | pacman plus the `paru` AUR helper (installed for you), enables `multilib` for Steam, handles GRUB and systemd-boot |
| `fedora_setup_system.sh` | Fedora 42+ (Workstation and spins, not Atomic) | Enables RPM Fusion for Steam and Discord |
| `opensuse_setup_system.sh` | openSUSE Tumbleweed and Slowroll | Uses openSUSE's non-OSS repo for Steam and Discord; `zypper dup` for the upgrade |
| `devuan_setup_system.sh` | Devuan 6 "Excalibur"+ | The Window Maker one: installs the desktop from [reedman-overlay](https://github.com/Reedman27/reedman-overlay) (`base desktop wmaker gaming`), writes a `startx` session, and gives Tailscale an init script since there's no systemd |

## What they install

| | Ubuntu / Pop!_OS | Vanilla OS | EndeavourOS / Arch | Fedora | openSUSE | Devuan |
|---|---|---|---|---|---|---|
| **Desktop** | the distro's own | the distro's own | the distro's own | the distro's own | the distro's own | Window Maker + wm-desktop, dockapps, picom, sxhkd, Thunar, PipeWire, Equibop (reedman-overlay) |
| **Discord** | official `.deb` | official `.deb` (in VSO) | `discord` (pacman) | RPM Fusion nonfree | non-OSS repo | official `.deb` |
| **Steam** | `steam-installer` (i386 enabled) | Flatpak | `steam` (multilib) | RPM Fusion nonfree | non-OSS repo | reedman-overlay `gaming` (contrib + i386) |
| **Tailscale** | Tailscale's apt repo | Tailscale's repo on the host via `abroot` | `tailscale` (pacman) | Tailscale's repo | Tailscale's repo | Tailscale's apt repo + init script |
| **Cider** | Cider's apt repo | Cider's apt repo | Cider's pacman repo | Cider's RPM repo | Cider's RPM repo | Cider's apt repo |
| **Dual-boot** | os-prober in GRUB (Pop!_OS: GRUB or systemd-boot check) | – | GRUB or systemd-boot check | os-prober in GRUB | os-prober in GRUB | os-prober in GRUB |

Every script also installs:

- **zsh** as the default shell, Oh My Zsh with autosuggestions, syntax highlighting and completions, and **the shared [`.zshrc`](.zshrc)** from this repo (your old one is backed up first). It runs fastfetch on launch and asks "user or system?" whenever you `flatpak install`
- **CLI tools**: git, neovim, alacritty, btop, fastfetch, zip, unzip
- **Flatpaks** (user scope): OpenBubbles, Bottles, VSCodium, LRCGET, LibreOffice, LocalSend, VLC and Sober, plus Extension Manager everywhere except Devuan. GNOME Tweaks (no longer on Flathub) comes from the distro repos on GNOME desktops
- **Fonts**: the JetBrainsMono, FiraCode, Hack, Meslo and Symbols Nerd Fonts into `~/.local/share/fonts`, and Nimbus Sans set up as **Helvetica** (see below)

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

* **Helvetica is a paid font**, so no distro can ship it. The scripts install Nimbus Sans (URW's free font with Helvetica's exact metrics) and add a fontconfig rule so anything asking for Helvetica or Helvetica Neue gets it. If you own the real Helvetica, put its files in `~/.local/share/fonts` and it takes over
* **proprietary apps come from their vendors' own repos**: Cider from repo.cider.sh (apt, pacman or RPM, following Cider's own instructions), Tailscale from pkgs.tailscale.com, Steam and Discord from RPM Fusion / openSUSE non-OSS where the distro has no official package. Cider's repo only gets skipped if its signing key can't be downloaded, since a repo without its key breaks every later update
* **fastfetch** isn't available on every Ubuntu/Pop!_OS base, so the scripts check if it's already available first and only fall back to the maintainer PPA if needed. it's installed separately too, so if fastfetch has a repo problem it can't drag the rest of your packages down with it
* **Pop!_OS gets a COSMIC-inspired Alacritty theme**: dark purple/indigo with transparency and a blur request. blur depends on compositor support, so worst case you just get transparency. existing configs get backed up first
* **Devuan installs its desktop prebuilt** from reedman-overlay's signed apt repo on GitHub Pages (built and signed by the overlay's CI). Only if that repo can't be reached does it fall back to building the packages locally, which is slower. Start Window Maker with `startx` from a text console
* **ownership fix**: at the end, anything in your home folder that isn't owned by you (left by `sudo`, or restored from another machine) is handed back to you. Files you already own aren't touched
* **separate scripts because distro packaging is different**: one mega-script would've just been distro-specific spaghetti

---

## Development & AI Assistance

linux-setup-scripts was developed with assistance from Anthropic's Claude AI
models, Claude Opus 5.5 and Claude Opus 5.6.

These models assisted with adding distros, debugging, testing in containers and
documentation. The project is maintained by Reedman27, who directs development
and makes project decisions.

*linux-setup-scripts is an independent project. It is not affiliated with,
sponsored by, or endorsed by Anthropic.*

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
PPAs, RPM Fusion) can break without warning; a failed install is logged as a
warning instead of stopping the run, and every run writes a timestamped log to `/tmp/` with
a pass/fail list at the end.

Why it exists: setting up a new Linux install should take one script, not an
hour of copying commands from twelve different tabs.

## License and credits

linux-setup-scripts is released under the [MIT License](LICENSE). © 2026
Reedman27. Installed software keeps its own license.
