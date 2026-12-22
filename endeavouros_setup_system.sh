#!/usr/bin/env bash
# ==============================================================================
# endeavouros_setup_system.sh
# Made by reedman27
# Supports: EndeavourOS (rolling release, any current ISO/point release),
#           plain Arch Linux, and other Arch-based installs that use pacman.
# ==============================================================================
# This script is completely safe to rerun (idempotent) and logs actions to a
# file, same as the other scripts in this repo. EndeavourOS is vanilla Arch
# underneath (pacman, no dpkg/apt anywhere), so the package-manager plumbing
# here looks nothing like the Ubuntu/Pop!_OS/Vanilla scripts even though the
# end result (Tailscale, Steam, Discord, Cider, the Flatpaks, fonts and the
# shared zsh setup) is the same lineup.
#
# There is deliberately NO Snap section -- Arch doesn't ship it and nothing
# here pulls it in.
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Configuration & Setup
# ------------------------------------------------------------------------------
LOG_FILE="/tmp/endeavouros_setup_$(date +%F_%H-%M-%S).log"
exec > >(tee -i "${LOG_FILE}") 2>&1

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

trap_error() {
    local parent_lineno="$1"
    local message="$2"
    local code="${3:-1}"
    echo -e "\n${RED}❌ Error: Command failed on line ${parent_lineno} (${message}) with exit code ${code}.${NC}"
    echo -e "${YELLOW}Check the log file for details: ${LOG_FILE}${NC}\n"
    exit "${code}"
}
trap 'trap_error ${LINENO} "$BASH_COMMAND" $?' ERR

log_info() { echo -e "${BLUE}[INFO]${NC} $1" >&2; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARNING]${NC} $1" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $1" >&2; }

if [[ $EUID -eq 0 ]]; then
    log_error "Please run this script as your regular user (with sudo privileges), not as root directly."
    exit 1
fi

echo "========================================================"
echo "    EndeavourOS Workstation Deployment & Setup Script     "
echo "========================================================"
log_info "Log file: ${LOG_FILE}"

# ------------------------------------------------------------------------------
# System Detection
# ------------------------------------------------------------------------------
if [ -f /etc/os-release ]; then
    OS_ID=$(grep -oP '(?<=^ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
else
    log_error "Could not read /etc/os-release. Is this an EndeavourOS/Arch system?"
    exit 1
fi

OS_ID_LIKE=$(grep -oP '(?<=^ID_LIKE=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
if [[ "${OS_ID}" != "endeavouros" && "${OS_ID}" != "arch" && " ${OS_ID_LIKE} " != *" arch "* ]]; then
    log_error "This script requires EndeavourOS, Arch Linux or an Arch-based distro (detected ID='${OS_ID}'). Refusing to run — it assumes pacman + an AUR helper are the package managers."
    exit 1
fi
log_info "Detected ${OS_ID} (Arch-based)."

if ! command -v pacman >/dev/null 2>&1; then
    log_error "pacman isn't available — this doesn't look like a working Arch/EndeavourOS install."
    exit 1
fi

# ------------------------------------------------------------------------------
# Base System Updates & Prep
# ------------------------------------------------------------------------------
log_info "Refreshing mirrors and upgrading the system..."
sudo pacman -Syu --noconfirm

log_info "Installing core system utilities..."
# base-devel + git are the actual prerequisites for building an AUR helper
# below (makepkg lives in base-devel); everything else here mirrors the
# curl/wget/gpg/zsh basics the other scripts install.
sudo pacman -S --needed --noconfirm \
    base-devel \
    git \
    curl \
    wget \
    gnupg \
    fwupd \
    jq \
    zsh

# Make zsh the default login shell if it isn't already
if [[ "$(basename "${SHELL:-}")" != "zsh" ]]; then
    log_info "Setting zsh as your default shell (takes effect on next login)..."
    chsh -s "$(command -v zsh)" "$USER" || log_warn "Could not change default shell automatically; run 'chsh -s \$(which zsh)' manually."
else
    log_info "zsh is already your default shell."
fi

# ------------------------------------------------------------------------------
# AUR Helper (paru)
# ------------------------------------------------------------------------------
# Nothing below needs the AUR any more (Cider comes from its own repo), but
# paru is the everyday AUR helper on this setup, so it still gets installed.
# paru-bin is used instead of plain `paru` so bootstrapping it doesn't require compiling
# Rust from source on a machine that, at this point in the script, has
# nothing but base-devel on it yet.
if command -v paru >/dev/null 2>&1; then
    log_info "paru is already installed — skipping."
else
    log_info "Installing paru (AUR helper)..."
    PARU_BUILD_DIR="$(mktemp -d)"
    if git clone --depth=1 https://aur.archlinux.org/paru-bin.git "${PARU_BUILD_DIR}/paru-bin"; then
        (cd "${PARU_BUILD_DIR}/paru-bin" && makepkg -si --noconfirm) \
            && log_success "paru installed." \
            || log_warn "makepkg failed to build/install paru-bin. Check the output above and re-run."
    else
        log_warn "Could not clone paru-bin from the AUR — check your network connection and re-run."
    fi
    rm -rf "${PARU_BUILD_DIR}"
fi

if ! command -v paru >/dev/null 2>&1; then
    log_warn "paru still isn't on PATH after the install attempt above — install it by hand if you want AUR packages."
fi

# ------------------------------------------------------------------------------
# Flatpak Setup
# ------------------------------------------------------------------------------
log_info "Setting up Flatpak environment..."
sudo pacman -S --needed --noconfirm flatpak
sudo flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo

# ------------------------------------------------------------------------------
# Multilib (needed for Steam)
# ------------------------------------------------------------------------------
log_info "Checking multilib repo (required for Steam)..."
if grep -qE '^\[multilib\]' /etc/pacman.conf; then
    log_info "multilib is already enabled."
else
    log_info "Enabling multilib in /etc/pacman.conf..."
    # The stock file has multilib commented out as a paired block:
    #   #[multilib]
    #   #Include = /etc/pacman.d/mirrorlist
    # Uncomment both lines of that specific pair rather than every commented
    # line in the file.
    sudo sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
    if ! grep -qE '^\[multilib\]' /etc/pacman.conf && ! grep -qE '^#\[multilib\]' /etc/pacman.conf; then
        # Some minimal images strip the block entirely instead of commenting it.
        printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' | sudo tee -a /etc/pacman.conf >/dev/null
    fi
    if grep -qE '^\[multilib\]' /etc/pacman.conf; then
        log_success "multilib enabled."
    else
        log_warn "Could not find/enable the commented [multilib] block in /etc/pacman.conf — enable it manually, then 'sudo pacman -Sy', if Steam fails to install below."
    fi
fi
sudo pacman -Sy --noconfirm

# ------------------------------------------------------------------------------
# Tailscale (official extra repo)
# ------------------------------------------------------------------------------
if pacman -Qi tailscale >/dev/null 2>&1; then
    log_info "Tailscale is already installed — skipping."
else
    log_info "Installing Tailscale..."
    sudo pacman -S --needed --noconfirm tailscale
fi

# ------------------------------------------------------------------------------
# Steam (multilib)
# ------------------------------------------------------------------------------
log_info "Installing Steam..."
sudo pacman -S --needed --noconfirm steam

# ------------------------------------------------------------------------------
# Cider (Cider Collective's official pacman repo)
# ------------------------------------------------------------------------------
# Taken from Cider's own instructions at https://cider.sh: import their signing
# key, add the [cidercollective] repo, then install `cider`. The repo is
# always added; only a failed key import skips it, because pacman refuses a
# repo whose signatures it can't check. Cider still needs a purchased licence
# from cider.sh to actually run.
CIDER_KEY_ID="A0CD6B993438E22634450CDD2A236C3F42A61682"
log_info "Setting up the Cider Collective pacman repository..."
if pacman -Qi cider >/dev/null 2>&1 || pacman -Qi cider-bin >/dev/null 2>&1; then
    log_info "Cider is already installed — skipping."
else
    CIDER_REPO_OK=false
    if grep -q '^\[cidercollective\]' /etc/pacman.conf; then
        CIDER_REPO_OK=true
    elif curl -fsSL https://repo.cider.sh/ARCH-GPG-KEY | sudo pacman-key --add - \
        && sudo pacman-key --lsign-key "${CIDER_KEY_ID}"; then
        printf '\n# Cider Collective Repository\n[cidercollective]\nSigLevel = Required TrustedOnly\nServer = https://repo.cider.sh/arch\n' \
            | sudo tee -a /etc/pacman.conf >/dev/null
        CIDER_REPO_OK=true
        log_success "Cider repository added."
    else
        log_warn "Could not import Cider's signing key from https://repo.cider.sh/ARCH-GPG-KEY; skipping Cider this run (re-run the script to retry)."
    fi
    if [[ "${CIDER_REPO_OK}" == true ]]; then
        sudo pacman -Sy --noconfirm
        sudo pacman -S --needed --noconfirm cider \
            && log_success "Cider installed — remember it needs a purchased license from https://cider.sh to actually run." \
            || log_warn "Cider failed to install from repo.cider.sh — re-run the script, or check https://cider.sh."
    fi
fi

# ------------------------------------------------------------------------------
# Discord (official extra repo)
# ------------------------------------------------------------------------------
log_info "Installing Discord..."
sudo pacman -S --needed --noconfirm discord

# ------------------------------------------------------------------------------
# Fastfetch (in official repos on Arch -- no PPA-style workaround needed here)
# ------------------------------------------------------------------------------
log_info "Installing fastfetch..."
sudo pacman -S --needed --noconfirm fastfetch

# ------------------------------------------------------------------------------
# User-Requested CLI/Dev Tools
# ------------------------------------------------------------------------------
log_info "Installing additional CLI/dev tools..."
sudo pacman -S --needed --noconfirm \
    alacritty \
    btop \
    neovim \
    zip \
    unzip

# ------------------------------------------------------------------------------
# Additional Flatpak Apps
# ------------------------------------------------------------------------------
log_info "Installing additional Flatpak apps..."
EXTRA_FLATPAKS=(
    "app.openbubbles.OpenBubbles"      # OpenBubbles - iMessage client
    "com.usebottles.bottles"           # Bottles - Wine prefix manager
    "com.vscodium.codium"              # VSCodium
    "net.lrclib.lrcget"                # LRCGET - lyrics downloader
    "org.libreoffice.LibreOffice"      # LibreOffice
    "org.localsend.localsend_app"      # LocalSend
    "org.videolan.VLC"                 # VLC
    "org.vinegarhq.Sober"              # Sober - Roblox client
    "com.mattjakeman.ExtensionManager" # GNOME Extension Manager
)
for app_id in "${EXTRA_FLATPAKS[@]}"; do
    flatpak install -y --user flathub "${app_id}" || log_warn "Failed to install ${app_id} via Flatpak."
done

# GNOME Tweaks left Flathub, so it comes from the distro's own repo, and only
# when GNOME is actually the desktop.
if command -v gnome-shell >/dev/null 2>&1; then
    log_info "Installing GNOME Tweaks..."
    sudo pacman -S --needed --noconfirm gnome-tweaks || log_warn "Failed to install GNOME Tweaks."
fi

# ------------------------------------------------------------------------------
# Bootloader / Dual-Boot (Windows) Detection
# ------------------------------------------------------------------------------
# EndeavourOS defaults to GRUB on most installs, but its own installer also
# offers systemd-boot as a choice, so detect which one is actually active
# instead of assuming GRUB (same approach as popos_setup_system.sh).
log_info "Detecting active bootloader for Windows dual-boot support..."

GRUB_DEFAULT_FILE="/etc/default/grub"
BOOTLOADER=""
if [[ -f "${GRUB_DEFAULT_FILE}" ]]; then
    BOOTLOADER="grub"
elif command -v bootctl >/dev/null 2>&1 && bootctl status 2>/dev/null | grep -i "systemd-boot" >/dev/null; then
    BOOTLOADER="systemd-boot"
fi

case "${BOOTLOADER}" in
    grub)
        log_info "GRUB detected — configuring os-prober..."
        sudo pacman -S --needed --noconfirm os-prober
        if grep -q '^GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
            sudo sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
        elif grep -q '^#GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
            sudo sed -i 's/^#GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
        else
            echo 'GRUB_DISABLE_OS_PROBER=false' | sudo tee -a "${GRUB_DEFAULT_FILE}" >/dev/null
        fi
        sudo grub-mkconfig -o /boot/grub/grub.cfg
        log_success "GRUB updated with os-prober enabled; Windows should now appear in the boot menu."
        ;;
    systemd-boot)
        log_info "systemd-boot detected. Heads up: it only auto-lists EFI loaders sitting on its OWN ESP — if Windows lives on a separate ESP (common on machines with multiple distros/OEM partition layouts), it's real and bootable but genuinely won't appear in EndeavourOS's boot menu. That's an architectural limit, not something to configure around."

        if command -v efibootmgr >/dev/null 2>&1; then
            LIVE_PARTUUIDS=$(lsblk -no PARTUUID 2>/dev/null | tr '[:upper:]' '[:lower:]')
            WIN_ENTRY_FOUND=false
            while IFS= read -r win_line; do
                WIN_GPT_UUID=$(echo "${win_line}" | grep -oP '(?<=GPT,)[0-9a-fA-F-]{36}' | tr '[:upper:]' '[:lower:]' || true)
                [[ -z "${WIN_GPT_UUID}" ]] && continue
                if echo "${LIVE_PARTUUIDS}" | grep -x "${WIN_GPT_UUID}" >/dev/null; then
                    WIN_PART=$(lsblk -no NAME,PARTUUID | awk -v u="${WIN_GPT_UUID}" 'tolower($2)==u{print $1}')
                    log_success "Live Windows Boot Manager confirmed on partition ${WIN_PART}. Use your machine's firmware boot menu at power-on (commonly F12/F10/Esc) to reach it, or run 'sudo efibootmgr' to note its Boot#### number and boot it once with 'sudo efibootmgr -n <num>' + reboot."
                    WIN_ENTRY_FOUND=true
                fi
            done < <(sudo efibootmgr -v 2>/dev/null | grep -i "windows boot manager")

            if [[ "${WIN_ENTRY_FOUND}" == false ]]; then
                log_warn "No live Windows Boot Manager entry found — any 'Windows Boot Manager' lines in 'sudo efibootmgr -v' point to partitions that no longer exist on this disk (stale NVRAM from a previous drive/install)."
            fi
        else
            log_warn "efibootmgr not found — install it to check Windows dual-boot status ('sudo pacman -S efibootmgr')."
        fi
        ;;
    *)
        log_warn "Could not determine active bootloader (no /etc/default/grub, and 'bootctl status' didn't report systemd-boot) — skipping Windows dual-boot detection."
        ;;
esac

# ------------------------------------------------------------------------------
# Fonts: Nerd Fonts + Helvetica
# ------------------------------------------------------------------------------
# Nerd Fonts come from the official ryanoasis/nerd-fonts release tarballs and
# go into ~/.local/share/fonts, where every app (Flatpaks included) sees them.
# Real Helvetica is a paid Linotype font that no distro is allowed to ship, so
# this installs Nimbus Sans from URW's free base-35 set (drawn as Helvetica's
# metric-compatible stand-in) and tells fontconfig to use it whenever anything
# asks for "Helvetica". If you own the real Helvetica, drop its files into
# ~/.local/share/fonts and it wins over the alias automatically.
log_info "Installing font tools and Nimbus Sans (Helvetica)..."
sudo pacman -S --needed --noconfirm fontconfig xz gsfonts

NERD_FONTS=(JetBrainsMono FiraCode Hack Meslo NerdFontsSymbolsOnly)
NERD_DIR="${HOME}/.local/share/fonts/NerdFonts"
mkdir -p "${NERD_DIR}"
for nf in "${NERD_FONTS[@]}"; do
    if compgen -G "${NERD_DIR}/${nf}/*" >/dev/null; then
        log_info "${nf} Nerd Font already installed — skipping."
        continue
    fi
    NF_TMP="$(mktemp -d)"
    if curl -fsSL -o "${NF_TMP}/${nf}.tar.xz" "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/${nf}.tar.xz" \
        && mkdir -p "${NERD_DIR}/${nf}" \
        && tar -xJf "${NF_TMP}/${nf}.tar.xz" -C "${NERD_DIR}/${nf}"; then
        log_success "${nf} Nerd Font installed."
    else
        rm -rf "${NERD_DIR:?}/${nf}"
        log_warn "Could not download the ${nf} Nerd Font; skipping."
    fi
    rm -rf "${NF_TMP}"
done

FC_CONF_DIR="${HOME}/.config/fontconfig/conf.d"
mkdir -p "${FC_CONF_DIR}"
cat > "${FC_CONF_DIR}/60-helvetica.conf" <<'FCEOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<!-- Written by linux-setup-scripts: use Nimbus Sans wherever Helvetica is asked for. -->
<fontconfig>
  <alias binding="same">
    <family>Helvetica</family>
    <prefer><family>Nimbus Sans</family><family>Nimbus Sans L</family><family>TeX Gyre Heros</family></prefer>
  </alias>
  <alias binding="same">
    <family>Helvetica Neue</family>
    <prefer><family>Nimbus Sans</family><family>Nimbus Sans L</family><family>TeX Gyre Heros</family></prefer>
  </alias>
</fontconfig>
FCEOF
fc-cache -f >/dev/null 2>&1 || log_warn "fc-cache failed; the new fonts will show up after you log in again."
if fc-match Helvetica 2>/dev/null | grep -i 'nimbus\|heros\|helvetica' >/dev/null; then
    log_success "Fonts installed; Helvetica resolves to: $(fc-match Helvetica)"
else
    log_warn "Helvetica doesn't resolve to Nimbus Sans yet ($(fc-match Helvetica 2>/dev/null)); it will fall back to the default sans."
fi

# ------------------------------------------------------------------------------
# Oh My Zsh + Plugins (the shared .zshrc pulled below assumes these exist)
# ------------------------------------------------------------------------------
log_info "Setting up Oh My Zsh..."
export ZSH="${HOME}/.oh-my-zsh"
if [[ -d "${ZSH}" ]]; then
    log_info "Oh My Zsh is already installed — skipping."
else
    # --unattended: don't drop into a new zsh session mid-script.
    # KEEP_ZSHRC=yes: we overwrite ~/.zshrc ourselves right after this, but
    # keep the installer from touching it (and from making its own backup)
    # first. CHSH=no: we already handle the default-shell switch above.
    if RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"; then
        log_success "Oh My Zsh installed to ${ZSH}."
    else
        log_warn "Oh My Zsh install script failed — the .zshrc pulled below won't work until you install it manually from https://ohmyz.sh."
    fi
fi

log_info "Installing zsh plugins (autosuggestions, syntax-highlighting, completions)..."
ZSH_CUSTOM="${ZSH_CUSTOM:-${ZSH}/custom}"
declare -A ZSH_PLUGIN_REPOS=(
    [zsh-autosuggestions]="https://github.com/zsh-users/zsh-autosuggestions"
    [zsh-syntax-highlighting]="https://github.com/zsh-users/zsh-syntax-highlighting"
    [zsh-completions]="https://github.com/zsh-users/zsh-completions"
)
for plugin_name in "${!ZSH_PLUGIN_REPOS[@]}"; do
    plugin_dir="${ZSH_CUSTOM}/plugins/${plugin_name}"
    if [[ -d "${plugin_dir}" ]]; then
        log_info "${plugin_name} already present — skipping."
    elif git clone --depth=1 "${ZSH_PLUGIN_REPOS[${plugin_name}]}" "${plugin_dir}"; then
        log_success "${plugin_name} installed."
    else
        log_warn "Failed to clone ${plugin_name} — the .zshrc's plugins=() line will error on it until you install it manually."
    fi
done

# ------------------------------------------------------------------------------
# Zsh Config (pulled straight from your linux-setup-scripts repo)
# ------------------------------------------------------------------------------
log_info "Fetching your .zshrc from linux-setup-scripts..."
ZSHRC_URL="https://github.com/Reedman27/linux-setup-scripts/raw/refs/heads/main/.zshrc"
if [[ -f "${HOME}/.zshrc" ]]; then
    cp "${HOME}/.zshrc" "${HOME}/.zshrc.bak.$(date +%s)"
    log_info "Backed up existing ~/.zshrc before overwriting."
fi
ZSHRC_TMP="$(mktemp)"
if curl -fsSL -o "${ZSHRC_TMP}" "${ZSHRC_URL}" && [[ -s "${ZSHRC_TMP}" ]] && mv -f "${ZSHRC_TMP}" "${HOME}/.zshrc"; then
    log_success "Downloaded .zshrc to ${HOME}/.zshrc."
else
    rm -f "${ZSHRC_TMP}"
    log_warn "Could not download .zshrc from ${ZSHRC_URL} — leaving your existing config as-is."
fi
log_info "Restart your shell (or 'source ~/.zshrc') to pick up the new config."

# ------------------------------------------------------------------------------
# Services & Final Verification
# ------------------------------------------------------------------------------
log_info "Enabling and launching Tailscale engine daemon..."
if command -v tailscale >/dev/null; then
    sudo systemctl enable tailscaled
    sudo systemctl start tailscaled
fi

log_info "Cleaning up orphaned packages and cache..."
ORPHANS=$(pacman -Qtdq 2>/dev/null || true)
if [[ -n "${ORPHANS}" ]]; then
    echo "${ORPHANS}" | sudo pacman -Rns --noconfirm - || log_warn "Some orphaned packages could not be removed — review manually with 'pacman -Qtdq'."
else
    log_info "No orphaned packages found."
fi
sudo pacman -Sc --noconfirm

echo "========================================================"
echo "                 Setup Verification Status              "
echo "========================================================"

check_install_status() {
    local pkg_name="$1"
    if pacman -Qi "$pkg_name" >/dev/null 2>&1; then
        log_success "$pkg_name is installed successfully."
    else
        log_warn "$pkg_name is NOT installed via pacman."
    fi
}

command -v paru >/dev/null 2>&1 && log_success "paru is installed." || log_warn "paru is NOT installed."

check_install_status "tailscale"
check_install_status "discord"
check_install_status "steam"

for cli_tool in alacritty btop fastfetch git neovim zip unzip; do
    check_install_status "${cli_tool}"
done

for fp_app in "Extension Manager" OpenBubbles Bottles VSCodium LRCGET LibreOffice LocalSend VLC Sober; do
    if flatpak list | grep "${fp_app}" >/dev/null; then
        log_success "${fp_app} (Flatpak) is installed."
    else
        log_warn "${fp_app} installation could not be verified."
    fi
done

if pacman -Qi cider >/dev/null 2>&1 || pacman -Qi cider-bin >/dev/null 2>&1; then
    log_success "Cider is installed (remember: still needs a purchased license from https://cider.sh to actually run)."
else
    log_warn "Cider is NOT installed."
fi

if [[ -d "${HOME}/.oh-my-zsh" ]]; then
    log_success "Oh My Zsh is installed."
else
    log_warn "Oh My Zsh could not be verified."
fi

echo "========================================================"
log_success "Setup complete! Please reboot your system to apply all changes."
log_info "To connect to your private network: sudo tailscale up"
echo "========================================================"

# ------------------------------------------------------------------------------
# Ownership Fix
# ------------------------------------------------------------------------------
log_info "Handing any files not owned by you in ${HOME} back to ${USER}..."
# -h: chown the symlink itself, never follow it (a root-owned link in ~ could point at a system file).
# Rootless container storage (podman/distrobox/VSO) uses subuid-owned files on purpose: leave it alone.
sudo find "${HOME}" -xdev -path "${HOME}/.local/share/containers" -prune -o ! -user "${USER}" -exec chown -h "${USER}:$(id -gn)" {} + 2>/dev/null || log_warn "Could not fix ownership of some files in ${HOME}."

# ------------------------------------------------------------------------------
# Reboot Prompt
# ------------------------------------------------------------------------------
REBOOT_CHOICE=""
printf '%s' "Reboot now to apply all changes? [y/N]: "
read -r REBOOT_CHOICE || true
case "${REBOOT_CHOICE}" in
    [yY]|[yY][eE][sS])
        log_info "Rebooting now..."
        sudo reboot
        ;;
    *)
        log_info "Skipping reboot. Remember to reboot manually before things like GRUB/bootloader changes fully apply."
        ;;
esac
