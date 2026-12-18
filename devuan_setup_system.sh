#!/usr/bin/env bash
# ==============================================================================
# devuan_setup_system.sh
# Made by reedman27
# Supports: Devuan 6 "Excalibur" and newer (sysvinit, runit or OpenRC).
# ==============================================================================
# Safe to re-run (idempotent) and logs everything to a file in /tmp, same as
# the other scripts in this repo. This is the Window Maker one: the desktop
# itself comes from reedman-overlay (https://github.com/Reedman27/reedman-overlay),
# whose bootstrap builds and installs the ReedMuhn base, desktop, wmaker and
# gaming metapackages (Window Maker, wm-desktop, the dockapps, picom, sxhkd,
# Thunar, Alacritty, PipeWire, Equibop, Steam, Wine...). On top of that it
# adds the same apps, fonts and zsh setup as the other scripts.
#
# Devuan has no systemd, so Tailscale gets a small init script here instead
# of `systemctl enable`.
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Configuration & Setup
# ------------------------------------------------------------------------------
LOG_FILE="/tmp/devuan_setup_$(date +%F_%H-%M-%S).log"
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
echo "    Devuan Workstation Deployment & Setup Script"
echo "========================================================"
log_info "Log file: ${LOG_FILE}"

# ------------------------------------------------------------------------------
# System Detection
# ------------------------------------------------------------------------------
if [[ ! -f /etc/os-release ]]; then
    log_error "Could not read /etc/os-release. Is this a Devuan system?"
    exit 1
fi
OS_ID=$(grep -oP '(?<=^ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_ID_LIKE=$(grep -oP '(?<=^ID_LIKE=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_CODENAME=$(grep -oP '(?<=^VERSION_CODENAME=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
OS_VERSION=$(grep -oP '(?<=^VERSION_ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)

if [[ "${OS_ID}" != "devuan" ]]; then
    log_error "This script requires Devuan (detected ID='${OS_ID}'). Refusing to run — it edits Devuan's apt sources and sets up a non-systemd init."
    exit 1
fi
# reedman-overlay's packages are built against Debian 13 "Trixie", which is
# what Excalibur tracks. Third-party repos (Tailscale) only know Debian names.
# Devuan writes two names here (e.g. "excalibur ceres"); the first is the release.
OS_CODENAME="${OS_CODENAME%% *}"
case "${OS_CODENAME}" in
    excalibur) DEBIAN_CODENAME="trixie" ;;
    freia)     DEBIAN_CODENAME="forky" ;;
    ceres)     DEBIAN_CODENAME="sid" ;;
    *)
        log_error "Devuan '${OS_CODENAME:-unknown}' is too old: this script needs Devuan 6 Excalibur or newer (reedman-overlay targets Debian 13 / Devuan 6)."
        exit 1
        ;;
esac
log_info "Detected Devuan ${OS_VERSION} (${OS_CODENAME}, Debian ${DEBIAN_CODENAME} base)."

# ------------------------------------------------------------------------------
# Base System Updates & Prep
# ------------------------------------------------------------------------------
log_info "Refreshing system packages..."
sudo apt update
sudo apt full-upgrade -y

log_info "Installing core system utilities..."
sudo apt install -y \
    curl \
    wget \
    gpg \
    ca-certificates \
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
# Window Maker Desktop (reedman-overlay)
# ------------------------------------------------------------------------------
# reedman-overlay's CI publishes its packages as a signed apt repo on GitHub
# Pages (wm-desktop, the dockapps, Equibop and the reedmuhn-* metapackages),
# so this just adds that repo and installs. Steam needs Devuan's contrib
# component and i386, which the overlay's enable-steam-prereqs.sh switches on.
# If the hosted repo can't be reached, it falls back to the overlay's
# bootstrap, which builds the same .debs on this machine.
REEDMUHN_REPO="https://reedman27.github.io/reedman-overlay/deb"
REEDMUHN_KEYRING="/usr/share/keyrings/reedmuhn-archive-keyring.gpg"
OVERLAY_DIR="${HOME}/.local/src/reedman-overlay"
log_info "Getting reedman-overlay into ${OVERLAY_DIR} (for its Steam prerequisites script)..."
if [[ -d "${OVERLAY_DIR}/.git" ]]; then
    git -C "${OVERLAY_DIR}" pull --ff-only || log_warn "Could not update reedman-overlay; using the copy that's already there."
else
    mkdir -p "$(dirname "${OVERLAY_DIR}")"
    git clone https://github.com/Reedman27/reedman-overlay.git "${OVERLAY_DIR}"
fi

log_info "Enabling contrib and i386 for Steam..."
sudo "${OVERLAY_DIR}/scripts/enable-steam-prereqs.sh" || log_warn "Could not enable contrib/i386; Steam may fail to install."

REEDMUHN_SETS=(reedmuhn-base reedmuhn-desktop reedmuhn-wmaker reedmuhn-gaming)
if curl -fsSL "https://reedman27.github.io/reedman-overlay/reedmuhn-archive-keyring.gpg" | sudo tee "${REEDMUHN_KEYRING}" >/dev/null \
    && [[ -s "${REEDMUHN_KEYRING}" ]] \
    && curl -fsS -o /dev/null "${REEDMUHN_REPO}/dists/${OS_CODENAME}/InRelease"; then
    echo "deb [signed-by=${REEDMUHN_KEYRING}] ${REEDMUHN_REPO} ${OS_CODENAME} main" \
        | sudo tee /etc/apt/sources.list.d/reedmuhn.list >/dev/null
    sudo apt update
    log_info "Installing Window Maker and the ReedMuhn base, desktop and gaming sets (prebuilt)..."
    sudo apt install -y "${REEDMUHN_SETS[@]}" \
        && log_success "Window Maker desktop installed from the ReedMuhn apt repo." \
        || log_warn "Installing from the ReedMuhn apt repo failed — scroll up for apt's error."
else
    sudo rm -f "${REEDMUHN_KEYRING}" /etc/apt/sources.list.d/reedmuhn.list
    log_warn "The ReedMuhn apt repo isn't reachable for '${OS_CODENAME}'; building the packages locally instead (slower)."
    # Read the build dependencies straight from the overlay's own package
    # recipes, so this list can't drift out of date when the overlay changes.
    mapfile -t OVERLAY_BUILD_DEPS < <(grep -h '^Build-Depends:' "${OVERLAY_DIR}"/deb/hosted/*/debian/control 2>/dev/null \
        | sed 's/^Build-Depends://' | tr ',' '\n' | sed 's/([^)]*)//g; s/|.*//; s/[[:space:]]//g; s/^debhelper-compat$/debhelper/' \
        | grep -v '^$' | sort -u || true)
    sudo apt install -y \
        build-essential dpkg-dev debhelper pkgconf python3 \
        libx11-dev libxext-dev libxft-dev libxinerama-dev libfontconfig-dev libdbus-1-dev libwraster-dev \
        "${OVERLAY_BUILD_DEPS[@]}"
    if "${OVERLAY_DIR}/bootstrap.sh" base desktop wmaker gaming; then
        log_success "Window Maker desktop built and installed from reedman-overlay."
    else
        log_warn "reedman-overlay's bootstrap failed — scroll up for its error, then run '${OVERLAY_DIR}/bootstrap.sh base desktop wmaker gaming' again."
    fi
fi

# ------------------------------------------------------------------------------
# Window Maker Session (startx)
# ------------------------------------------------------------------------------
# Same session reedman-overlay sets up on Chimera: one session bus, picom,
# your autostart file, then wmaker. A display manager picks Window Maker
# from its own session list instead, so this only matters for `startx`.
log_info "Writing the Window Maker session files..."
if [[ -e "${HOME}/.xinitrc" ]] && ! grep -q 'reedmuhn' "${HOME}/.xinitrc"; then
    cp "${HOME}/.xinitrc" "${HOME}/.xinitrc.bak.$(date +%s)"
    log_info "Backed up your old ~/.xinitrc."
fi
cat > "${HOME}/.xinitrc" <<'XINIT'
#!/bin/sh
# reedmuhn: Window Maker session for startx
[ -f "$HOME/.Xresources" ] && xrdb -merge "$HOME/.Xresources"
xsetroot -solid '#2b2b3a' -cursor_name left_ptr
command -v picom >/dev/null && [ -z "${REEDMUHN_NO_COMPOSITOR:-}" ] && picom -b 2>/dev/null
[ -x "$HOME/.config/reedmuhn/autostart" ] && "$HOME/.config/reedmuhn/autostart" &
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
  exec dbus-run-session wmaker
else
  exec wmaker
fi
XINIT
chmod +x "${HOME}/.xinitrc"

mkdir -p "${HOME}/.config/reedmuhn"
if [[ ! -e "${HOME}/.config/reedmuhn/autostart" ]]; then
    cat > "${HOME}/.config/reedmuhn/autostart" <<'AUTO'
#!/bin/sh
# Started with every Window Maker session. Add your own lines below.
for p in wmnotify wmmenud; do command -v "$p" >/dev/null && "$p" & done
command -v sxhkd >/dev/null && sxhkd &
exit 0
AUTO
    chmod +x "${HOME}/.config/reedmuhn/autostart"
fi

# ------------------------------------------------------------------------------
# Tailscale (pkgs.tailscale.com, Debian repo)
# ------------------------------------------------------------------------------
if dpkg -s tailscale >/dev/null 2>&1; then
    log_info "Tailscale is already installed — skipping repo setup."
else
    log_info "Adding the Tailscale repository (Debian ${DEBIAN_CODENAME})..."
    if curl -fsSL "https://pkgs.tailscale.com/stable/debian/${DEBIAN_CODENAME}.noarmor.gpg" \
        | sudo tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null; then
        echo "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian ${DEBIAN_CODENAME} main" \
            | sudo tee /etc/apt/sources.list.d/tailscale.list >/dev/null
    else
        log_warn "Could not download Tailscale's signing key; Tailscale will be skipped."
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

sudo apt update

# ------------------------------------------------------------------------------
# Apps from the repositories
# ------------------------------------------------------------------------------
apt_install() {
    local label="$1"; shift
    log_info "Installing ${label}..."
    sudo apt install -y "$@" || log_warn "Failed to install ${label}."
}
[[ -f /etc/apt/sources.list.d/tailscale.list ]] && apt_install "Tailscale" tailscale
if [[ -f /etc/apt/sources.list.d/cider.list ]]; then
    if apt-cache show cider >/dev/null 2>&1; then
        apt_install "Cider (needs a purchased licence from https://cider.sh to run)" cider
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
fi
apt_install "CLI/dev tools" alacritty btop fastfetch neovim zip unzip

# ------------------------------------------------------------------------------
# Discord (official .deb; Equibop from the desktop set is installed as well)
# ------------------------------------------------------------------------------
log_info "Installing Discord..."
DISCORD_DEB="$(mktemp --suffix=.deb)"
if curl -fsSL -o "${DISCORD_DEB}" "https://discord.com/api/download?platform=linux&format=deb"; then
    sudo apt install -y "${DISCORD_DEB}" || log_warn "Downloaded Discord's .deb but the install failed."
else
    log_warn "Could not download Discord's .deb; skipping."
fi
rm -f "${DISCORD_DEB}"

# ------------------------------------------------------------------------------
# Tailscale Service (no systemd here)
# ------------------------------------------------------------------------------
# Tailscale's .deb only ships a systemd unit. On sysvinit/OpenRC/runit-with-
# sysv-compat, a plain init.d script started at boot does the same job,
# using the same /etc/default/tailscaled settings file the .deb installs.
if command -v tailscaled >/dev/null 2>&1 && [[ ! -d /run/systemd/system ]]; then
    if [[ ! -f /etc/init.d/tailscaled ]]; then
        log_info "Installing an init script for tailscaled..."
        sudo tee /etc/init.d/tailscaled >/dev/null <<'INIT'
#!/bin/sh
### BEGIN INIT INFO
# Provides:          tailscaled
# Required-Start:    $network $remote_fs $syslog
# Required-Stop:     $network $remote_fs $syslog
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: Tailscale node agent
### END INIT INFO
# Written by linux-setup-scripts (devuan_setup_system.sh).
DAEMON=/usr/sbin/tailscaled
PIDFILE=/run/tailscaled.pid
PORT=41641
FLAGS=""
[ -r /etc/default/tailscaled ] && . /etc/default/tailscaled
[ -x "$DAEMON" ] || exit 0
. /lib/lsb/init-functions
case "$1" in
  start)
    log_daemon_msg "Starting Tailscale" "tailscaled"
    mkdir -p /var/lib/tailscale /run/tailscale
    "$DAEMON" --cleanup >/dev/null 2>&1
    start-stop-daemon --start --quiet --background --make-pidfile --pidfile "$PIDFILE" --exec "$DAEMON" -- \
      --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --port="$PORT" $FLAGS
    log_end_msg $?
    ;;
  stop)
    log_daemon_msg "Stopping Tailscale" "tailscaled"
    start-stop-daemon --stop --quiet --retry 15 --pidfile "$PIDFILE" --remove-pidfile
    "$DAEMON" --cleanup >/dev/null 2>&1
    log_end_msg 0
    ;;
  restart|force-reload) "$0" stop; "$0" start ;;
  status) status_of_proc -p "$PIDFILE" "$DAEMON" tailscaled ;;
  *) echo "Usage: $0 {start|stop|restart|status}"; exit 2 ;;
esac
INIT
        sudo chmod 755 /etc/init.d/tailscaled
    fi
    sudo update-rc.d tailscaled defaults >/dev/null 2>&1 || log_warn "Could not register tailscaled to start at boot."
    sudo service tailscaled start || log_warn "Could not start tailscaled; try 'sudo service tailscaled start'."
fi

# ------------------------------------------------------------------------------
# Flatpak Setup
# ------------------------------------------------------------------------------
log_info "Setting up Flathub..."
sudo apt install -y flatpak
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
)
for app_id in "${EXTRA_FLATPAKS[@]}"; do
    flatpak install -y --user flathub "${app_id}" || log_warn "Failed to install ${app_id} via Flatpak."
done

# ------------------------------------------------------------------------------
# GRUB / Dual-Boot (Windows) Detection
# ------------------------------------------------------------------------------
GRUB_DEFAULT_FILE="/etc/default/grub"
if [[ -f "${GRUB_DEFAULT_FILE}" ]]; then
    log_info "Enabling os-prober so GRUB lists Windows..."
    sudo apt install -y os-prober
    if grep -q '^GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
        sudo sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
    elif grep -q '^#GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
        sudo sed -i 's/^#GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
    else
        echo 'GRUB_DISABLE_OS_PROBER=false' | sudo tee -a "${GRUB_DEFAULT_FILE}" >/dev/null
    fi
    sudo update-grub
    log_success "GRUB updated with os-prober enabled."
else
    log_warn "${GRUB_DEFAULT_FILE} not found; skipping Windows dual-boot detection."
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
sudo apt install -y fontconfig xz-utils fonts-urw-base35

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
# Final Verification
# ------------------------------------------------------------------------------
echo "========================================================"
echo "                 Setup Verification Status              "
echo "========================================================"
for pkg in reedmuhn-base reedmuhn-desktop reedmuhn-wmaker reedmuhn-gaming wmaker wm-desktop tailscale discord cider alacritty btop fastfetch git neovim zip unzip zsh; do
    if dpkg -s "${pkg}" >/dev/null 2>&1; then
        log_success "${pkg} is installed."
    else
        log_warn "${pkg} is NOT installed."
    fi
done
for fp_app in OpenBubbles Bottles VSCodium LRCGET LibreOffice LocalSend VLC Sober; do
    if flatpak list | grep "${fp_app}" >/dev/null; then
        log_success "${fp_app} (Flatpak) is installed."
    else
        log_warn "${fp_app} installation could not be verified."
    fi
done
[[ -d "${HOME}/.oh-my-zsh" ]] && log_success "Oh My Zsh is installed." || log_warn "Oh My Zsh could not be verified."

echo "========================================================"
log_success "Setup complete!"
log_info "Start Window Maker with 'startx' from a text console (or pick it in your login screen)."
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

