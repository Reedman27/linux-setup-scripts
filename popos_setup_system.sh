#!/usr/bin/env bash
# ==============================================================================
# popos_setup_system.sh
# Made by reedman27
# Supports: Pop!_OS 22.04 LTS & newer, including the COSMIC desktop releases.
# ==============================================================================
# This script is completely safe to rerun (idempotent), logs actions to a file,
# and automatically falls back to older Ubuntu-base codenames if third-party
# vendors have not yet published packages for your exact release.
#
# Pop!_OS is a normal mutable Debian/apt root filesystem on top of an Ubuntu
# LTS base -- there is no host/subsystem split and no image-based updates to
# worry about (that's Vanilla OS's model, not this one). Everything below,
# including Tailscale and Discord, installs directly via plain `apt`/`curl` on
# the live system, exactly like ubuntu_setup_system.sh does. Nothing here
# uses `host-shell`, `abroot`, or any other atomic/immutable-host tooling --
# that would assume a system this script doesn't run on.
# ==============================================================================

set -Eeuo pipefail

# ------------------------------------------------------------------------------
# Configuration & Setup
# ------------------------------------------------------------------------------
LOG_FILE="/tmp/popos_setup_$(date +%F_%H-%M-%S).log"
exec > >(tee -i "${LOG_FILE}") 2>&1

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Error Handler
trap_error() {
    local parent_lineno="$1"
    local message="$2"
    local code="${3:-1}"
    echo -e "\n${RED}❌ Error: Command failed on line ${parent_lineno} (${message}) with exit code ${code}.${NC}"
    echo -e "${YELLOW}Check the log file for details: ${LOG_FILE}${NC}\n"
    exit "${code}"
}
trap 'trap_error ${LINENO} "$BASH_COMMAND" $?' ERR

# Informational headers
log_info() { echo -e "${BLUE}[INFO]${NC} $1" >&2; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARNING]${NC} $1" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $1" >&2; }

# Check privileges
if [[ $EUID -eq 0 ]]; then
    log_error "Please run this script as your regular user (with sudo privileges), not as root directly."
    exit 1
fi

echo "========================================================"
echo "      Pop!_OS Workstation Deployment & Setup Script       "
echo "========================================================"
log_info "Log file: ${LOG_FILE}"

# ------------------------------------------------------------------------------
# System Detection
# ------------------------------------------------------------------------------
if [ -f /etc/os-release ]; then
    # Learn variables from os-release without polluting global scope.
    # grep -oP returns exit 1 when the field is absent, which under
    # pipefail would otherwise trip the generic ERR trap instead of
    # this function's own error message, so we tolerate that here.
    OS_ID=$(grep -oP '(?<=^ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
    OS_ID_LIKE=$(grep -oP '(?<=^ID_LIKE=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
    # Pop!_OS's own VERSION_CODENAME (when present at all) refers to Pop
    # itself, not something any third-party Ubuntu-keyed apt repo (Tailscale,
    # Tailscale) will recognize. Pop!_OS additionally ships an UBUNTU_CODENAME
    # field naming the actual Ubuntu LTS base it's built on -- prefer that,
    # and fall back to VERSION_CODENAME only if it's somehow absent.
    POP_BASE_CODENAME=$(grep -oP '(?<=^UBUNTU_CODENAME=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)
    UBUNTU_CODENAME="${POP_BASE_CODENAME:-$(grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)}"
    UBUNTU_RELEASE=$(grep -oP '(?<=VERSION_ID=).*' /etc/os-release 2>/dev/null | tr -d '"' || true)

    # Refuse to run on anything that isn't actually Pop!_OS. This script
    # purges Snap and rewrites apt sources, so it needs to be sure it's on
    # the OS it thinks it is before touching any of that.
    if [[ "${OS_ID}" != "pop" ]]; then
        log_error "This script requires Pop!_OS (detected ID='${OS_ID}'). Refusing to run — it modifies repos and purges Snap based on assumptions specific to Pop!_OS. Use ubuntu_setup_system.sh on plain Ubuntu instead."
        exit 1
    fi

    if [[ -z "${UBUNTU_CODENAME}" ]]; then
        log_error "Could not determine the Ubuntu base codename (checked UBUNTU_CODENAME and VERSION_CODENAME) from /etc/os-release."
        exit 1
    fi
else
    log_error "Could not read /etc/os-release. Is this a Pop!_OS system?"
    exit 1
fi

log_info "Detected Pop!_OS ${UBUNTU_RELEASE} (Ubuntu base: ${UBUNTU_CODENAME})"

# List of codenames to try in descending chronological order for fallbacks.
# Pop!_OS only ever tracks Ubuntu LTS bases (no interim releases), so this
# list is narrower than ubuntu_setup_system.sh's.
CODENAME_FALLBACKS=("noble" "jammy" "focal")

# Helper to find the best working codename for repositories that check codenames
find_working_codename() {
    local repo_base_url="$1"
    local test_path_suffix="$2" # e.g., "dists/{codename}/Release"

    # First, test the system's actual codename
    local test_url="${repo_base_url}/${test_path_suffix//\{codename\}/${UBUNTU_CODENAME}}"
    if curl -sSf -o /dev/null --connect-timeout 5 "${test_url}" 2>/dev/null; then
        echo "${UBUNTU_CODENAME}"
        return 0
    fi

    # Fallback search
    log_warn "Repository doesn't officially support '${UBUNTU_CODENAME}' yet. Finding best fallback..."
    for fallback in "${CODENAME_FALLBACKS[@]}"; do
        # Skip if it is the same as current (already tested)
        [[ "$fallback" == "$UBUNTU_CODENAME" ]] && continue

        test_url="${repo_base_url}/${test_path_suffix//\{codename\}/${fallback}}"
        if curl -sSf -o /dev/null --connect-timeout 5 "${test_url}" 2>/dev/null; then
            log_info "-> Found working fallback codename: ${fallback}"
            echo "${fallback}"
            return 0
        fi
    done

    # Hard safety default if nothing is reachable
    log_error "Could not verify repository reachability. Defaulting to 'noble' fallback."
    echo "noble"
}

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
    software-properties-common \
    apt-transport-https \
    fwupd \
    zsh

# Make zsh the default login shell if it isn't already
if [[ "$(basename "${SHELL:-}")" != "zsh" ]]; then
    log_info "Setting zsh as your default shell (takes effect on next login)..."
    chsh -s "$(command -v zsh)" "$USER" || log_warn "Could not change default shell automatically; run 'chsh -s \$(which zsh)' manually."
else
    log_info "zsh is already your default shell."
fi

# ------------------------------------------------------------------------------
# Snap Removal (Optional, comment out if you prefer Snaps)
# ------------------------------------------------------------------------------
# ------------------------------------------------------------------------------
# Snap Removal (Optional, comment out if you prefer Snaps)
# ------------------------------------------------------------------------------
log_info "Checking for Snap presence..."
# Pop!_OS doesn't ship snapd out of the box, so this block is a no-op on a
# stock install. It's kept anyway in case Snap was added manually later, or
# a home directory was restored from an Ubuntu system. Don't rely on a
# single `dpkg -s snapd` check — look for any of: the snapd package, the
# snap binary, the /snap directory, or leftover snap-store launcher files,
# and if ANY of those are found, run the full purge.
SNAP_PRESENT=0
dpkg -s snapd >/dev/null 2>&1 && SNAP_PRESENT=1
command -v snap >/dev/null 2>&1 && SNAP_PRESENT=1
[ -d /snap ] && SNAP_PRESENT=1
[ -d /var/lib/snapd ] && SNAP_PRESENT=1
dpkg -l | grep -i '^ii.*snapd' >/dev/null && SNAP_PRESENT=1
ls /var/lib/snapd/desktop/applications/*snap-store* >/dev/null 2>&1 && SNAP_PRESENT=1

if [ "$SNAP_PRESENT" -eq 1 ]; then
    log_warn "Snap components detected — purging Snap environment entirely..."

    # Safety net: before touching anything, mark core desktop packages as
    # manually installed. Purging snapd can leave some desktop components
    # looking "orphaned" to apt if they were ever pulled in as a dependency
    # of a snap-related package, and `autoremove --purge` below would happily
    # take them out along with snapd if we didn't protect them first. This
    # covers both System76's COSMIC desktop (Pop 24.04+) and the legacy
    # GNOME-based desktop (Pop 22.04 and earlier) so it's safe either way.
    log_info "Protecting Pop!_OS desktop packages from autoremove..."
    DESKTOP_GUARD_PKGS=(pop-desktop system76-power cosmic-session cosmic-greeter cosmic-files gnome-shell gnome-session gdm3 gnome-control-center nautilus pop-shell)
    for pkg in "${DESKTOP_GUARD_PKGS[@]}"; do
        dpkg -s "$pkg" >/dev/null 2>&1 && sudo apt-mark manual "$pkg" >/dev/null 2>&1 || true
    done

    # Stop services safely
    sudo systemctl stop snapd.service snapd.socket snapd.seeded.service 2>/dev/null || true
    sudo systemctl disable snapd.service snapd.socket snapd.seeded.service 2>/dev/null || true

    # Remove existing snaps (reverse order to handle dependencies), including
    # the Snap Store itself, base/core snaps, and anything left running
    if command -v snap >/dev/null 2>&1; then
        # Two passes: first regular snaps, then remaining base/core/gnome-* runtime snaps
        for snap in $(snap list 2>/dev/null | awk '!/^Name|^refreshed/ {print $1}' | grep -v -E '^(core|core1[0-9]|core2[0-9]|bare|snapd)$' | tac); do
            sudo snap remove --purge "$snap" 2>/dev/null || true
        done
        for snap in $(snap list 2>/dev/null | awk '!/^Name|^refreshed/ {print $1}' | tac); do
            sudo snap remove --purge "$snap" 2>/dev/null || true
        done
    fi

    # Purge the snapd package and any related packages apt knows about
    sudo apt purge -y snapd 2>/dev/null || true
    # Only snapd's own companion packages, matched by NAME. (The old pattern
    # matched any package whose description mentioned "snap", e.g. snapshot tools.)
    mapfile -t SNAP_PKGS < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null \
        | awk '$1 ~ /^ii/ && $2 ~ /^(snapd|snap-confine|ubuntu-core-launcher|gnome-software-plugin-snap|snapd-desktop-integration)(:|$)/ {print $2}')
    if (( ${#SNAP_PKGS[@]} )); then
        sudo apt purge -y "${SNAP_PKGS[@]}" 2>/dev/null || true
    fi

    # Guarded autoremove: dry-run first and bail instead of purging if GNOME
    # or the desktop metapackage would be swept up as a side effect.
    AUTOREMOVE_PREVIEW=$(apt-get -s autoremove --purge 2>/dev/null | grep -E '^Remv' || true)
    if echo "${AUTOREMOVE_PREVIEW}" | grep -iE 'gnome|ubuntu-desktop|pop-desktop|cosmic|gdm3' >/dev/null; then
        log_error "autoremove would remove GNOME/desktop packages as a side effect of the Snap purge — skipping autoremove to protect your desktop."
        log_warn "Review manually with: apt-get -s autoremove --purge"
    else
        sudo apt autoremove -y --purge
    fi

    # Clear lingering directory layouts and desktop launcher leftovers
    rm -rf "$HOME/snap" "$HOME/.snap" "$HOME/.config/snapd"
    sudo rm -rf /snap /var/snap /var/lib/snapd /var/cache/snapd /usr/lib/snapd
    sudo rm -f /var/lib/dpkg/info/snapd.* 2>/dev/null || true
    # Remove any stray Snap Store launcher entries that survive the purge
    sudo find /usr/share/applications /var/lib/snapd -iname "*snap-store*" -delete 2>/dev/null || true
    rm -f "$HOME/.local/share/applications/"*snap-store* 2>/dev/null || true

    # Prevent snapd from getting reinstalled accidentally by apt updates
    # (e.g. as a dependency of firefox-snap-shim or similar transitional packages)
    cat <<EOF | sudo tee /etc/apt/preferences.d/nosnap.pref >/dev/null
Package: snapd
Pin: release a=*
Pin-Priority: -10
EOF
    log_success "Snap completely purged and pinned off."
else
    log_info "No Snap components detected — nothing to remove."
fi

# ------------------------------------------------------------------------------
# Flatpak Setup
# ------------------------------------------------------------------------------
log_info "Setting up Flatpak environment..."
sudo apt install -y flatpak gnome-software gnome-software-plugin-flatpak

# Add Flathub repo for both scopes so either "user" or "system" installs
# work out of the box once the interactive picker (added below) is used.
sudo flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo

# ------------------------------------------------------------------------------
# Tailscale Installation
# ------------------------------------------------------------------------------
if dpkg -s tailscale >/dev/null 2>&1; then
    log_info "Tailscale is already installed — skipping repo setup and install."
else
    log_info "Configuring Tailscale repository..."
    # Resolve best Tailscale target codename
    TS_CODENAME=$(find_working_codename "https://pkgs.tailscale.com/stable/ubuntu" "dists/{codename}/Release")

    curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${TS_CODENAME}.noarmor.gpg" \
        | sudo tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null

    echo "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/ubuntu ${TS_CODENAME} main" \
        | sudo tee /etc/apt/sources.list.d/tailscale.list >/dev/null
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
# Fastfetch (installed standalone, decoupled from the CLI tools group below)
# ------------------------------------------------------------------------------
# fastfetch is NOT in noble/jammy's default apt repos at all, so bundling it
# into the same `apt install` line as alacritty/btop/git/neovim/zip/unzip is
# exactly what bit us before: apt 404s on "Unable to locate package
# fastfetch" and, under `set -Eeuo pipefail`, takes that ENTIRE line down
# with it -- none of those other, perfectly fine tools get installed either.
# Handle fastfetch entirely on its own here instead: check whether it's
# already installed, and if not, add the maintainer PPA and install just
# fastfetch by itself so a hiccup here can never hold the rest of the CLI
# tools hostage again. The PPA add is guarded the same way as Cider above so
# a flaky Launchpad mirror can't take the whole script down either.
log_info "Checking whether fastfetch is already installed..."
if dpkg -s fastfetch >/dev/null 2>&1; then
    log_info "fastfetch is already installed — skipping."
else
    if ! apt-cache show fastfetch >/dev/null 2>&1; then
        log_info "fastfetch not found in default repos — adding maintainer PPA (ppa:zhangsongcui3371/fastfetch)..."
        if sudo add-apt-repository -y ppa:zhangsongcui3371/fastfetch >/dev/null 2>&1; then
            sudo apt update
        else
            log_warn "Could not add the fastfetch PPA (Launchpad may be unreachable) — fastfetch install below may fail."
        fi
    fi

    if apt-cache show fastfetch >/dev/null 2>&1; then
        log_info "Installing fastfetch..."
        sudo apt install -y fastfetch \
            && log_success "fastfetch installed." \
            || log_warn "fastfetch failed to install — grab it manually from https://github.com/fastfetch-cli/fastfetch/releases if needed."
    else
        log_warn "fastfetch still isn't available after adding the PPA — grab it manually from https://github.com/fastfetch-cli/fastfetch/releases."
    fi
fi

# ------------------------------------------------------------------------------
# User-Requested CLI/Dev Tools
# ------------------------------------------------------------------------------
# fastfetch is deliberately NOT in this list anymore -- see the standalone
# block above for why.
log_info "Installing additional CLI/dev tools..."
sudo apt install -y \
    alacritty \
    btop \
    git \
    neovim \
    zip \
    unzip

# ------------------------------------------------------------------------------
# Alacritty Frosted-Glass Theme (real values from your exported COSMIC theme)
# ------------------------------------------------------------------------------
# Every color and the opacity value below come straight from a Dark.ron
# theme exported via Settings -> Appearance -> Export, NOT a hand-picked
# guess like earlier drafts of this script. bg_color, accent, and the
# accent_*/ext_*/bright_* palette entries map onto Alacritty's ANSI slots
# below; opacity uses the theme's own alpha_map.medium value since this
# theme's frosted level is set to "Medium" (frosted_windows: true confirms
# frosting is actually enabled, not just assumed).
# One caveat still applies: `blur = true` is Alacritty's documented
# request-a-blur-from-the-compositor flag, officially confirmed working on
# macOS/KDE Wayland. cosmic-comp is also wlroots-based, so this is a
# reasonable ask, not a guaranteed-supported combo -- worst case it's simply
# ignored and you get the flat translucent opacity underneath, no error.
log_info "Applying frosted-glass Alacritty theme..."
ALACRITTY_CONFIG_DIR="${HOME}/.config/alacritty"
ALACRITTY_CONFIG_FILE="${ALACRITTY_CONFIG_DIR}/alacritty.toml"
mkdir -p "${ALACRITTY_CONFIG_DIR}"
if [[ -f "${ALACRITTY_CONFIG_FILE}" ]]; then
    cp "${ALACRITTY_CONFIG_FILE}" "${ALACRITTY_CONFIG_FILE}.bak.$(date +%s)"
    log_info "Backed up existing alacritty.toml before overwriting."
fi
cat > "${ALACRITTY_CONFIG_FILE}" <<'EOF'
# Frosted-glass theme, pulled directly from an exported COSMIC Dark.ron.
# Generated by popos_setup_system.sh -- tweak freely, this won't be
# overwritten unless you rerun the setup script.

[window]
opacity = 0.7615
blur = true
dynamic_padding = true

[window.padding]
x = 10
y = 10

[colors.primary]
background = "#2B2E34"
foreground = "#E2E2E2"

[colors.cursor]
text = "#2B2E34"
cursor = "#E79CFE"

[colors.normal]
black   = "#1B1B1B"
red     = "#FDA1A0"
green   = "#92CF9C"
yellow  = "#F7E062"
blue    = "#63D0DF"
magenta = "#E79CFE"
cyan    = "#48B9C7"
white   = "#ABABAB"

[colors.bright]
black   = "#5E5E5E"
red     = "#FFA090"
green   = "#5EDB8C"
yellow  = "#FEDB40"
blue    = "#3E88FF"
magenta = "#CF7DFF"
cyan    = "#A1C0EB"
white   = "#FFFFFF"
EOF
log_success "Frosted-glass Alacritty theme written to ${ALACRITTY_CONFIG_FILE}."

# ------------------------------------------------------------------------------
# Steam Prep (Multiarch)
# ------------------------------------------------------------------------------
log_info "Enabling 32-bit (i386) architecture for Steam..."
sudo dpkg --add-architecture i386

# ------------------------------------------------------------------------------
# Bootloader / Dual-Boot (Windows) Detection
# ------------------------------------------------------------------------------
# Pop!_OS 24.04 defaults to systemd-boot (managed via kernelstub), not GRUB —
# /etc/default/grub simply won't exist on a stock install. Detect which
# bootloader is actually active and handle Windows detection the right way
# for each, instead of assuming GRUB and silently no-op'ing on systemd-boot.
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
        sudo apt install -y os-prober
        # Modern GRUB ships with os-prober disabled by default (CVE-2020-10713
        # hardening). Dual-boot setups need it enabled to detect Windows.
        if grep -q '^GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
            sudo sed -i 's/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
        elif grep -q '^#GRUB_DISABLE_OS_PROBER=' "${GRUB_DEFAULT_FILE}"; then
            sudo sed -i 's/^#GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' "${GRUB_DEFAULT_FILE}"
        else
            echo 'GRUB_DISABLE_OS_PROBER=false' | sudo tee -a "${GRUB_DEFAULT_FILE}" >/dev/null
        fi
        sudo update-grub
        log_success "GRUB updated with os-prober enabled; Windows should now appear in the boot menu."
        ;;
    systemd-boot)
        log_info "systemd-boot detected. Heads up: it only auto-lists EFI loaders sitting on its OWN ESP — if Windows lives on a separate ESP (common on machines with multiple distros/OEM partition layouts), it's real and bootable but genuinely won't appear in Pop!_OS's boot menu. That's an architectural limit, not something to configure around."

        if command -v efibootmgr >/dev/null 2>&1; then
            # NVRAM can retain "Windows Boot Manager" entries left over from a
            # drive/partition that no longer exists (e.g. after a reinstall or
            # swapping disks). Cross-check each entry's GPT partition UUID
            # against partitions that are actually still on this machine
            # before trusting it, instead of taking efibootmgr's word for it.
            LIVE_PARTUUIDS=$(lsblk -no PARTUUID 2>/dev/null | tr '[:upper:]' '[:lower:]')
            WIN_ENTRY_FOUND=false
            while IFS= read -r win_line; do
                WIN_GPT_UUID=$(echo "${win_line}" | grep -oP '(?<=GPT,)[0-9a-fA-F-]{36}' | tr '[:upper:]' '[:lower:]' || true)
                [[ -z "${WIN_GPT_UUID}" ]] && continue
                if echo "${LIVE_PARTUUIDS}" | grep -x "${WIN_GPT_UUID}" >/dev/null; then
                    WIN_PART=$(lsblk -no NAME,PARTUUID | awk -v u="${WIN_GPT_UUID}" 'tolower($2)==u{print $1}')
                    log_success "Live Windows Boot Manager confirmed on partition ${WIN_PART} (matches a real partition on this disk, not a stale NVRAM entry). Since it's registered directly with the firmware, use your machine's firmware boot menu at power-on (commonly F12/F10/Esc) to reach it, or run 'sudo efibootmgr' to note its Boot#### number and boot it once with 'sudo efibootmgr -n <num>' + reboot."
                    WIN_ENTRY_FOUND=true
                fi
            done < <(sudo efibootmgr -v 2>/dev/null | grep -i "windows boot manager")

            if [[ "${WIN_ENTRY_FOUND}" == false ]]; then
                log_warn "No live Windows Boot Manager entry found — any 'Windows Boot Manager' lines in 'sudo efibootmgr -v' point to partitions that no longer exist on this disk (stale NVRAM from a previous drive/install). If you still expect to dual-boot Windows, verify it's actually installed and its ESP's bootmgfw.efi may need repairing from Windows recovery media (bootrec /fixboot)."
            fi
        else
            log_warn "efibootmgr not found — install it to check Windows dual-boot status ('sudo apt install efibootmgr')."
        fi
        ;;
    *)
        log_warn "Could not determine active bootloader (no /etc/default/grub, and 'bootctl status' didn't report systemd-boot) — skipping Windows dual-boot detection. Check manually with 'bootctl status' or 'sudo update-grub'."
        ;;
esac

# ------------------------------------------------------------------------------
# APT Refresh & Target Installation
# ------------------------------------------------------------------------------
log_info "Updating system package list with new software sources..."
sudo apt update

# Install Tailscale
if dpkg -s tailscale >/dev/null 2>&1; then
    log_info "Tailscale already installed — skipping."
else
    log_info "Installing Tailscale..."
    sudo apt install -y tailscale
fi

# Install Steam
log_info "Installing Steam..."
if apt-cache show steam-installer >/dev/null 2>&1; then
    sudo apt install -y steam-installer
else
    sudo apt install -y steam:i386
fi

# Install Cider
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
# Discord Installation (no apt repo; official .deb)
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

# GNOME Tweaks left Flathub, so it comes from the distro's own repo, and only
# when GNOME is actually the desktop.
if command -v gnome-shell >/dev/null 2>&1; then
    log_info "Installing GNOME Tweaks..."
    sudo apt install -y gnome-tweaks || log_warn "Failed to install GNOME Tweaks."
fi

# ------------------------------------------------------------------------------
# Services & Final Verification
# ------------------------------------------------------------------------------
log_info "Enabling and launching Tailscale engine daemon..."
if command -v tailscale >/dev/null; then
    sudo systemctl enable tailscaled
    sudo systemctl start tailscaled
fi

log_info "Cleaning up local packages and cache..."
FINAL_AUTOREMOVE_PREVIEW=$(apt-get -s autoremove 2>/dev/null | grep -E '^Remv' || true)
if echo "${FINAL_AUTOREMOVE_PREVIEW}" | grep -iE 'gnome|ubuntu-desktop|pop-desktop|cosmic|gdm3' >/dev/null; then
    log_error "Final autoremove would remove GNOME/desktop packages — skipping to protect your desktop."
    log_warn "Review manually with: apt-get -s autoremove"
else
    sudo apt autoremove -y
fi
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

# Verify installation of core targets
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

check_install_status "tailscale"
check_install_status "discord"

# steam-installer is a bootstrapper metapackage; dpkg may not register a
# package literally named "steam" until Steam's first launch/self-update,
# so check for either name before calling it not-installed.
if dpkg -s "steam-installer" >/dev/null 2>&1 || dpkg -s "steam" >/dev/null 2>&1; then
    log_success "Steam is installed successfully."
else
    log_warn "Steam is NOT installed via APT."
fi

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

if dpkg -s "cider" >/dev/null 2>&1; then
    log_success "Cider is installed (remember: still needs a purchased license from https://cider.sh to actually run)."
else
    log_warn "Cider is NOT installed via APT."
fi

echo "========================================================"
log_success "Setup complete! Please reboot your system to apply all changes."
log_info "To connect to your private network: sudo tailscale up"
echo "========================================================"

# ------------------------------------------------------------------------------
# Ownership Fix
# ------------------------------------------------------------------------------
# A bunch of the steps above ran under sudo (repo files, keyrings, the Snap
# purge, apt itself), and it's easy for something under $HOME to accidentally
# end up root-owned along the way. Hand everything in $HOME back to you
# before finishing up.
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
        log_info "Skipping reboot. Remember to reboot manually before things like GRUB/Snap changes fully apply."
        ;;
esac
