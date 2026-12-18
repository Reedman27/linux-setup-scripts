#!/usr/bin/env bash
# ==============================================================================
# vanillaos_setup_system.sh
# Made by reedman27
# Supports: Vanilla OS 3.x "Reunion" and newer.
# ==============================================================================
# This script is completely safe to rerun (idempotent) and logs actions to a
# file. It assumes you're running it from the DEFAULT terminal (Black Box),
# which drops you inside the VSO subsystem automatically -- that's what makes
# plain `apt` work here even though Vanilla OS's actual host root is immutable.
#
# There is deliberately NO Snap section. Vanilla OS doesn't ship it, doesn't
# need it, and nothing here tries to reintroduce it.
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Configuration & Setup
# ------------------------------------------------------------------------------
LOG_FILE="/tmp/vanillaos_setup_$(date +%F_%H-%M-%S).log"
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
echo "     Vanilla OS Workstation Deployment & Setup Script     "
echo "========================================================"
log_info "Log file: ${LOG_FILE}"

# ------------------------------------------------------------------------------
# System Detection & VSO Sanity Check
# ------------------------------------------------------------------------------
if [ -f /etc/os-release ]; then
    OS_ID=$(grep -oP '(?<=^ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
    OS_VERSION=$(grep -oP '(?<=VERSION_ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
else
    log_error "Could not read /etc/os-release."
    exit 1
fi

if [[ "${OS_ID}" != "vanilla" ]]; then
    log_error "This script requires Vanilla OS (detected ID='${OS_ID}'). Refusing to run — it modifies repos and installs packages that assume Vanilla's VSO/apt environment."
    exit 1
else
    log_info "Detected Vanilla OS ${OS_VERSION}"
fi

if ! command -v apt >/dev/null 2>&1; then
    log_error "apt isn't available. Are you running this from the default Black Box terminal (inside the VSO subsystem), not the raw host shell?"
    exit 1
fi

# ------------------------------------------------------------------------------
# Base System Prep
# ------------------------------------------------------------------------------
log_info "Refreshing VSO/apt package lists..."
sudo apt update
# Deliberately no `apt full-upgrade` here: this only touches the VSO
# subsystem's own package set, not the immutable host image, and a setup
# script silently pulling a big upgrade before it's even installed anything
# is more surprise than anyone asked for. Use `vso upgrade` / ABRoot's own
# update path if you want the subsystem or host image refreshed.

log_info "Installing core system utilities..."
sudo apt install -y \
    curl \
    wget \
    gpg \
    ca-certificates \
    apt-transport-https \
    zsh \
    jq

if [[ "$(basename "${SHELL:-}")" != "zsh" ]]; then
    log_info "Setting zsh as your default shell (takes effect on next login)..."
    chsh -s "$(command -v zsh)" "$USER" || log_warn "Could not change default shell automatically; run 'chsh -s \$(which zsh)' manually."
else
    log_info "zsh is already your default shell."
fi

# ------------------------------------------------------------------------------
# Flatpak Setup
# ------------------------------------------------------------------------------
# Vanilla OS ships Flatpak + Flathub preconfigured out of the box, but this is
# safe to rerun and covers a from-scratch/minimal install too.
log_info "Ensuring Flathub is registered for both scopes..."
sudo flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo

# ------------------------------------------------------------------------------
# Tailscale Installation -- REAL HOST INSTALL, NOT VSO, NOT A CONTAINER
# ------------------------------------------------------------------------------
# You need tailscaled actually driving the host's routing/DNS (Mullvad exit
# nodes through Tailscale included), so it cannot live in VSO or a distrobox
# -- neither can touch the real host network namespace. On Vanilla OS the
# host is immutable, so this is a two-phase, reboot-gated process:
#   1. `host-shell` to drop the apt key + repo file straight onto the host's
#      /etc (that part of the host is mutable and persists on its own).
#   2. `abroot pkg add tailscale` to actually pull the tailscale package into
#      the host's /usr -- this builds a new atomic image state and does NOT
#      take effect until you reboot into it.
# This exact combo isn't officially documented by the Vanilla OS team for
# Tailscale specifically (their own maintainers point people at building a
# custom image instead), so treat this as the closest faithful non-container
# path using Vanilla's own primitives, not a guaranteed-works recipe. If
# `abroot pkg add` can't see the new repo, you may need to add the repo/key
# via `abroot pkg add --dry-run` or check `abroot pkg --help` on your actual
# box -- and `abroot rollback` is your safety net if a transaction goes bad.
TAILSCALE_MARKER="${HOME}/.cache/vanillaos-setup/tailscale-host-queued"

# Ask the host what it actually is instead of hardcoding a codename (same
# spirit as ubuntu_setup_system.sh's find_working_codename, but we can just
# read the host's real VERSION_CODENAME via host-shell rather than guessing).
# Still fall back to probing Tailscale's repo directly in case that exact
# codename isn't published there yet.
find_tailscale_debian_codename() {
    local host_codename=""
    if command -v host-shell >/dev/null 2>&1; then
        host_codename=$(host-shell grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
    fi

    local candidates=()
    [[ -n "${host_codename}" ]] && candidates+=("${host_codename}")
    candidates+=("trixie" "bookworm" "sid")

    local tried=()
    for candidate in "${candidates[@]}"; do
        # Skip duplicates (e.g. host_codename already being "trixie")
        [[ " ${tried[*]} " == *" ${candidate} "* ]] && continue
        tried+=("${candidate}")
        if curl -sSf -o /dev/null --connect-timeout 5 "https://pkgs.tailscale.com/stable/debian/${candidate}.tailscale-keyring.list" 2>/dev/null; then
            echo "${candidate}"
            return 0
        fi
    done

    log_warn "Could not verify a working Tailscale/Debian codename (tried: ${tried[*]}). Defaulting to 'trixie' — check manually if the repo write below fails."
    echo "trixie"
}

if command -v host-shell >/dev/null 2>&1 && host-shell bash -c 'command -v tailscale' >/dev/null 2>&1; then
    log_info "Tailscale is already installed on the host — skipping install, will just make sure the service is on."
elif [[ -f "${TAILSCALE_MARKER}" ]]; then
    log_warn "Tailscale host install was already queued in a previous run. Reboot (if you haven't) so the new host image with tailscale actually becomes active, then re-run this script to enable + log in."
else
    TS_CODENAME=$(find_tailscale_debian_codename)
    log_info "Using Tailscale/Debian codename: ${TS_CODENAME}"
    log_info "Adding Tailscale's apt repo/key directly to the host (persists in /etc, no reboot needed for this part)..."
    mkdir -p "$(dirname "${TAILSCALE_MARKER}")"
    host-shell pkexec bash -c "
        install -d -m 0755 /usr/share/keyrings
        curl -fsSL https://pkgs.tailscale.com/stable/debian/${TS_CODENAME}.noarmor.gpg -o /usr/share/keyrings/tailscale-archive-keyring.gpg
        curl -fsSL https://pkgs.tailscale.com/stable/debian/${TS_CODENAME}.tailscale-keyring.list -o /etc/apt/sources.list.d/tailscale.list
    " || log_warn "Could not write Tailscale repo/key to the host — double check pkgs.tailscale.com/stable/debian/${TS_CODENAME} actually exists."

    log_info "Queuing tailscale onto the host image via abroot (this needs a reboot to take effect)..."
    if host-shell sudo abroot pkg add tailscale; then
        touch "${TAILSCALE_MARKER}"
        log_warn "Tailscale is QUEUED, not yet installed. Reboot to switch into the new host image, then re-run this script to enable tailscaled + log in."
    else
        log_warn "abroot pkg add failed — check 'abroot status' and 'abroot pkg --help' on the host directly. This may need the Vanilla custom-image route instead: https://github.com/vanilla-os/custom-image"
    fi
fi

# ------------------------------------------------------------------------------
# Cider Repository (Cider Collective's official apt repo)
# ------------------------------------------------------------------------------
# Taken from Cider's own instructions at https://cider.sh. The repo is always
# added; only a failed key download skips it, because a source with no key
# would make every later 'apt update' fail. Cider still needs a purchased
# licence from cider.sh to actually run.
log_info "Adding the Cider Collective apt repository..."
if curl -fsSL https://repo.cider.sh/APT-GPG-KEY | sudo gpg --dearmor --yes -o /usr/share/keyrings/cider-archive-keyring.gpg; then
    echo "deb [signed-by=/usr/share/keyrings/cider-archive-keyring.gpg] https://repo.cider.sh/apt stable main" \
        | sudo tee /etc/apt/sources.list.d/cider.list >/dev/null
    log_success "Cider repository added."
else
    log_warn "Could not download Cider's signing key from https://repo.cider.sh/APT-GPG-KEY; skipping the Cider repo this run (re-run the script to retry)."
fi

# ------------------------------------------------------------------------------
# User-Requested CLI/Dev Tools (VSO subsystem, not the immutable host)
# ------------------------------------------------------------------------------
# These land in the default VSO subsystem, not on the immutable host image --
# that's the intended, Vanilla-OS-recommended home for everyday CLI/dev
# tooling (Vanilla's own docs discourage touching the host directly except
# for things like kernel modules/drivers). No change needed here for
# anything in this list.
log_info "Installing additional CLI/dev tools..."
sudo apt install -y \
    alacritty \
    btop \
    fastfetch \
    git \
    neovim \
    zip \
    unzip

# ------------------------------------------------------------------------------
# APT Refresh & Target Installation
# ------------------------------------------------------------------------------
log_info "Updating package lists with new sources..."
sudo apt update

# NOTE: Cider Collective's repo docs are explicit that a valid license
# (purchased from cider.sh) is required for USE even though the package
# itself installs for free — installing here does not activate it.
log_info "Installing Cider..."
if apt-cache show cider >/dev/null 2>&1; then
    sudo apt install -y cider \
        && log_success "Cider installed — remember it needs a purchased license from https://cider.sh to actually run; the apt package alone doesn't include one." \
        || log_warn "Cider failed to install from repo.cider.sh — re-run the script, or check https://cider.sh."
else
    log_warn "Cider's apt repo is up but its package index is empty, so apt can't see the package. Installing the newest .deb from the same repo's pool instead (the repo stays set up, so normal updates resume once Cider fixes its index)."
    case "$(dpkg --print-architecture)" in
        amd64) CIDER_ARCH="x64" ;;
        arm64) CIDER_ARCH="arm64" ;;
        *)     CIDER_ARCH="" ;;
    esac
    CIDER_DEB_NAME=""
    if [[ -n "${CIDER_ARCH}" ]]; then
        CIDER_DEB_NAME=$(curl -fsSL https://repo.cider.sh/apt/pool/main/ \
            | grep -o "cider-v[0-9.]*-linux-${CIDER_ARCH}\.deb" | sort -uV | tail -n1 || true)
    fi
    if [[ -n "${CIDER_DEB_NAME}" ]]; then
        CIDER_DEB="$(mktemp --suffix=.deb)"
        if curl -fsSL -o "${CIDER_DEB}" "https://repo.cider.sh/apt/pool/main/${CIDER_DEB_NAME}" \
            && sudo apt install -y "${CIDER_DEB}"; then
            log_success "Cider installed from ${CIDER_DEB_NAME} — remember it needs a purchased license from https://cider.sh to actually run."
        else
            log_warn "Could not download or install ${CIDER_DEB_NAME}; check https://cider.sh."
        fi
        rm -f "${CIDER_DEB}"
    else
        log_warn "Couldn't find a Cider .deb for this CPU in https://repo.cider.sh/apt/pool/main/; skipping Cider."
    fi
fi

# ------------------------------------------------------------------------------
# Steam (Flatpak — Debian sid's apt path for Steam is unreliable/needs
# contrib+non-free wrangling; Flatpak is the actually-maintained route here)
# ------------------------------------------------------------------------------
log_info "Installing Steam via Flatpak..."
flatpak install -y --user flathub com.valvesoftware.Steam || log_warn "Failed to install Steam via Flatpak."

# ------------------------------------------------------------------------------
# Discord Installation (official .deb, installed inside the VSO subsystem)
# ------------------------------------------------------------------------------
log_info "Installing Discord..."
DISCORD_DEB="$(mktemp --suffix=.deb)"
if curl -fsSL -o "${DISCORD_DEB}" "https://discord.com/api/download?platform=linux&format=deb"; then
    sudo apt install -y "${DISCORD_DEB}" || log_warn "Downloaded Discord's .deb but the install failed — check ${DISCORD_DEB} manually."
    rm -f "${DISCORD_DEB}"
else
    rm -f "${DISCORD_DEB}"
    log_warn "Could not download Discord .deb; skipping."
fi

# ------------------------------------------------------------------------------
# GNOME Extension Manager - Flatpak, --user scope
# ------------------------------------------------------------------------------
log_info "Installing GNOME Extension Manager via Flatpak..."
flatpak install -y --user flathub com.mattjakeman.ExtensionManager || log_warn "Failed to install Extension Manager via Flatpak."


# ------------------------------------------------------------------------------
# Additional Flatpak Apps (pulled from your existing Fedora flatpak list)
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
)
for app_id in "${EXTRA_FLATPAKS[@]}"; do
    flatpak install -y --user flathub "${app_id}" || log_warn "Failed to install ${app_id} via Flatpak."
done

# ------------------------------------------------------------------------------
# Services & Cleanup
# ------------------------------------------------------------------------------
log_info "Enabling Tailscale on the host (post-reboot only — it's not there until the new host image is active)..."
if command -v host-shell >/dev/null 2>&1 && host-shell bash -c 'command -v tailscale' >/dev/null 2>&1; then
    if host-shell sudo systemctl enable --now tailscaled; then
        log_success "tailscaled is running on the host."
    else
        log_warn "Could not enable tailscaled on the host via systemctl — check it manually with 'host-shell sudo systemctl status tailscaled'."
    fi
    log_info "Not logged in yet? Run: host-shell sudo tailscale up"
else
    log_warn "tailscale isn't on the host yet — either you haven't rebooted since it was queued, or the abroot pkg add step above didn't succeed. Re-run this script after rebooting."
fi

log_info "Cleaning up local packages and cache..."
sudo apt autoremove -y
sudo apt autoclean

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
sudo apt install -y fontconfig xz-utils fonts-urw-base35
# Packages installed here live inside the VSO subsystem, which host apps can't
# see, so copy Nimbus Sans into your home font folder as well.
mkdir -p "${HOME}/.local/share/fonts/URW"
find /usr/share/fonts -iname 'NimbusSans*' -type f -exec cp -n {} "${HOME}/.local/share/fonts/URW/" \; 2>/dev/null || true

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
# Verification
# ------------------------------------------------------------------------------
echo "========================================================"
echo "                 Setup Verification Status              "
echo "========================================================"

check_install_status() {
    local pkg_name="$1"
    if dpkg -s "$pkg_name" >/dev/null 2>&1; then
        log_success "$pkg_name is installed successfully."
    else
        log_warn "$pkg_name is NOT installed via APT."
    fi
}

check_install_status "discord"
if command -v host-shell >/dev/null 2>&1 && host-shell bash -c 'command -v tailscale' >/dev/null 2>&1; then
    log_success "tailscale is installed on the host."
else
    log_warn "tailscale is NOT on the host yet — queued and waiting on a reboot, or something failed above."
fi

for cli_tool in alacritty btop fastfetch git neovim zip unzip; do
    check_install_status "${cli_tool}"
done

for fp_app in Steam "Extension Manager" OpenBubbles Bottles VSCodium LRCGET LibreOffice LocalSend VLC Sober; do
    if flatpak list | grep "${fp_app}" >/dev/null; then
        log_success "${fp_app} (Flatpak) is installed."
    else
        log_warn "${fp_app} installation could not be verified."
    fi
done

if dpkg -s "cider" >/dev/null 2>&1; then
    log_success "Cider is installed via apt (remember: still needs a purchased license from https://cider.sh to actually run)."
else
    log_warn "Cider is NOT installed via apt."
fi

echo "========================================================"
log_success "Setup complete!"
log_info "To connect to your private network: sudo tailscale up"
echo "========================================================"

# ------------------------------------------------------------------------------
# Ownership Fix
# ------------------------------------------------------------------------------
# This script is meant to run after copying/restoring a previous home
# directory onto a fresh Vanilla OS install -- those restored files can keep
# the old system's UID/GID, leaving them inaccessible to the current user.
# On top of that, a bunch of the steps above ran under sudo (repo files,
# keyrings, apt itself), so it's easy for something under $HOME to end up
# root-owned too. Reassign everything back to you before finishing up.
log_info "Handing any files not owned by you in ${HOME} back to ${USER}..."
# -h: chown the symlink itself, never follow it (a root-owned link in ~ could point at a system file).
# Rootless container storage (podman/distrobox/VSO) uses subuid-owned files on purpose: leave it alone.
sudo find "${HOME}" -xdev -path "${HOME}/.local/share/containers" -prune -o ! -user "${USER}" -exec chown -h "${USER}:$(id -gn)" {} + 2>/dev/null || log_warn "Could not fix ownership of some files in ${HOME}."

REBOOT_CHOICE=""
printf '%s' "Reboot now to make sure the shell/session changes fully apply? [y/N]: "
read -r REBOOT_CHOICE || true
case "${REBOOT_CHOICE}" in
    [yY]|[yY][eE][sS])
        log_info "Rebooting now..."
        sudo reboot
        ;;
    *)
        log_info "Skipping reboot. Log out/in at least once to pick up the zsh shell change."
        ;;
esac
