#!/usr/bin/env bash
# ==============================================================================
# opensuse_setup_system.sh
# Made by reedman27
# Supports: openSUSE Tumbleweed and openSUSE Slowroll.
#           Not Leap (too old for this package set) and not the transactional
#           Aeon/Kalpa/MicroOS editions.
# ==============================================================================
# Safe to re-run (idempotent) and logs everything to a file in /tmp, same as
# the other scripts in this repo. Proprietary apps come from their own
# repositories: Steam and Discord from openSUSE's own non-OSS repo, Tailscale
# from pkgs.tailscale.com, Cider from repo.cider.sh.
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Configuration & Setup
# ------------------------------------------------------------------------------
LOG_FILE="/tmp/opensuse_setup_$(date +%F_%H-%M-%S).log"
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
echo "    openSUSE Workstation Deployment & Setup Script"
echo "========================================================"
log_info "Log file: ${LOG_FILE}"

# ------------------------------------------------------------------------------
# System Detection
# ------------------------------------------------------------------------------
if [[ ! -f /etc/os-release ]]; then
    log_error "Could not read /etc/os-release. Is this a openSUSE system?"
    exit 1
fi
OS_ID=$(grep -oP '(?<=^ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_ID_LIKE=$(grep -oP '(?<=^ID_LIKE=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_CODENAME=$(grep -oP '(?<=^VERSION_CODENAME=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_VERSION=$(grep -oP '(?<=^VERSION_ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)

case "${OS_ID}" in
    opensuse-tumbleweed) SUSE_REPO_PATH="tumbleweed" ;;
    opensuse-slowroll)   SUSE_REPO_PATH="slowroll" ;;
    *)
        log_error "This script requires openSUSE Tumbleweed or Slowroll (detected ID='${OS_ID}'). Refusing to run."
        exit 1
        ;;
esac
if command -v transactional-update >/dev/null 2>&1 && findmnt -no OPTIONS / 2>/dev/null | grep -w ro >/dev/null; then
    log_error "This system has a read-only root (Aeon/Kalpa/MicroOS). Use transactional-update or distrobox there instead."
    exit 1
fi
log_info "Detected ${OS_ID}."

ZYPPER=(sudo zypper --non-interactive --gpg-auto-import-keys)

# ------------------------------------------------------------------------------
# Base System Updates & Prep
# ------------------------------------------------------------------------------
log_info "Refreshing repositories and upgrading the system (zypper dup)..."
"${ZYPPER[@]}" refresh
"${ZYPPER[@]}" dup

log_info "Installing core system utilities..."
"${ZYPPER[@]}" install --no-recommends \
    curl \
    wget \
    gpg2 \
    fwupd \
    jq \
    git \
    zsh

if [[ "$(basename "${SHELL:-}")" != "zsh" ]]; then
    log_info "Setting zsh as your default shell (takes effect on next login)..."
    chsh -s "$(command -v zsh)" "$USER" || log_warn "Could not change default shell automatically; run 'chsh -s \$(which zsh)' manually."
else
    log_info "zsh is already your default shell."
fi

# ------------------------------------------------------------------------------
# Non-OSS Repository: where Steam and Discord come from
# ------------------------------------------------------------------------------
if zypper --non-interactive lr -u 2>/dev/null | grep "/${SUSE_REPO_PATH}/repo/non-oss" >/dev/null; then
    log_info "openSUSE non-OSS repository is already configured."
    sudo zypper --non-interactive mr -e repo-non-oss >/dev/null 2>&1 || true
else
    log_info "Adding openSUSE's non-OSS repository..."
    "${ZYPPER[@]}" addrepo -f "https://download.opensuse.org/${SUSE_REPO_PATH}/repo/non-oss/" repo-non-oss
fi

# ------------------------------------------------------------------------------
# Tailscale Repository (pkgs.tailscale.com)
# ------------------------------------------------------------------------------
if zypper --non-interactive lr -u 2>/dev/null | grep 'pkgs.tailscale.com' >/dev/null; then
    log_info "Tailscale repository already configured."
else
    log_info "Adding the Tailscale repository..."
    sudo rpm --import https://pkgs.tailscale.com/stable/opensuse/tumbleweed/repo.gpg \
        && "${ZYPPER[@]}" addrepo -g -r https://pkgs.tailscale.com/stable/opensuse/tumbleweed/tailscale.repo \
        || log_warn "Could not add the Tailscale repository; Tailscale will come from openSUSE's own repo instead."
fi

# ------------------------------------------------------------------------------
# Cider Repository (Cider Collective's official RPM repo)
# ------------------------------------------------------------------------------
# Taken from Cider's own instructions at https://cider.sh, written as a zypper
# repo file. The repo is always added; only a failed key import skips it.
# Cider still needs a purchased licence from cider.sh to actually run.
if [[ -f /etc/zypp/repos.d/cidercollective.repo ]]; then
    log_info "Cider repository already configured."
elif sudo rpm --import https://repo.cider.sh/RPM-GPG-KEY; then
    sudo tee /etc/zypp/repos.d/cidercollective.repo >/dev/null <<'REPO'
[cidercollective]
name=Cider Collective Repository
baseurl=https://repo.cider.sh/rpm/RPMS
type=rpm-md
enabled=1
autorefresh=1
gpgcheck=1
gpgkey=https://repo.cider.sh/RPM-GPG-KEY
REPO
    log_success "Cider repository added."
else
    log_warn "Could not import Cider's signing key from https://repo.cider.sh/RPM-GPG-KEY; skipping Cider this run (re-run the script to retry)."
fi

"${ZYPPER[@]}" refresh

# ------------------------------------------------------------------------------
# Apps from the repositories
# ------------------------------------------------------------------------------
zypper_install() {
    local label="$1"; shift
    log_info "Installing ${label}..."
    "${ZYPPER[@]}" install "$@" || log_warn "Failed to install ${label}."
}
zypper_install "Tailscale" tailscale
zypper_install "Steam" steam
zypper_install "Discord" discord
if [[ -f /etc/zypp/repos.d/cidercollective.repo ]]; then
    zypper_install "Cider (needs a purchased licence from https://cider.sh to run)" Cider
fi
zypper_install "CLI/dev tools" alacritty btop fastfetch neovim zip unzip

# ------------------------------------------------------------------------------
# Flatpak Setup
# ------------------------------------------------------------------------------
log_info "Setting up Flathub..."
"${ZYPPER[@]}" install flatpak
sudo flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo

# ------------------------------------------------------------------------------
# Flatpak Apps
# ------------------------------------------------------------------------------
log_info "Installing Flatpak apps..."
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
    "${ZYPPER[@]}" install gnome-tweaks || log_warn "Failed to install GNOME Tweaks."
fi

# ------------------------------------------------------------------------------
# GRUB / Dual-Boot (Windows) Detection
# ------------------------------------------------------------------------------
GRUB_DEFAULT_FILE="/etc/default/grub"
if [[ -f "${GRUB_DEFAULT_FILE}" ]] && [[ -d /boot/grub2 ]]; then
    log_info "Enabling os-prober so GRUB lists Windows..."
    "${ZYPPER[@]}" install os-prober
    if grep -q '^GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
        sudo sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
    else
        echo 'GRUB_DISABLE_OS_PROBER=false' | sudo tee -a "${GRUB_DEFAULT_FILE}" >/dev/null
    fi
    sudo grub2-mkconfig -o /boot/grub2/grub.cfg
    log_success "GRUB updated with os-prober enabled."
else
    log_warn "GRUB not found (Tumbleweed may be using systemd-boot); skipping Windows dual-boot detection. Use your firmware's boot menu to reach Windows."
fi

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
sudo zypper --non-interactive install --no-recommends fontconfig xz urw-base35-fonts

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
if command -v tailscale >/dev/null 2>&1; then
    log_info "Enabling the Tailscale daemon..."
    sudo systemctl enable --now tailscaled
fi

echo "========================================================"
echo "                 Setup Verification Status              "
echo "========================================================"
for pkg in tailscale steam discord Cider alacritty btop fastfetch git neovim zip unzip zsh; do
    if rpm -q "${pkg}" >/dev/null 2>&1; then
        log_success "${pkg} is installed."
    else
        log_warn "${pkg} is NOT installed."
    fi
done
for fp_app in "Extension Manager" OpenBubbles Bottles VSCodium LRCGET LibreOffice LocalSend VLC Sober; do
    if flatpak list | grep "${fp_app}" >/dev/null; then
        log_success "${fp_app} (Flatpak) is installed."
    else
        log_warn "${fp_app} installation could not be verified."
    fi
done
[[ -d "${HOME}/.oh-my-zsh" ]] && log_success "Oh My Zsh is installed." || log_warn "Oh My Zsh could not be verified."

echo "========================================================"
log_success "Setup complete!"
log_info "To connect to your private network: sudo tailscale up"
echo "========================================================"

# ------------------------------------------------------------------------------
# Ownership Fix
# ------------------------------------------------------------------------------
# Several steps above ran under sudo, and a home folder restored from another
# machine can keep that machine's owner. Hand anything in $HOME that isn't
# yours back to you, without touching files that already are.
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
        log_info "Skipping reboot. Remember to reboot before the shell and bootloader changes fully apply."
        ;;
esac

