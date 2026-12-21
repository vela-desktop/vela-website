#!/usr/bin/env bash
# Vela installer for https://velade.org/install/
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

fail() {
    echo "Vela installer: $*" >&2
    exit 1
}

check_system() {
    local kernel
    kernel=$(uname -r)
    [[ $kernel =~ ^([0-9]+)\.([0-9]+) ]] &&
        (( BASH_REMATCH[1] > 6 || (BASH_REMATCH[1] == 6 && BASH_REMATCH[2] >= 5) )) ||
        fail "Vela requires Linux 6.5 or newer."
    [[ $(uname -m) == x86_64 ]] || fail "Vela packages require an x86-64-v3 CPU."

    # Same per-CPU Linux flags as Vela's session/vela-cpu-check
    # (Brando Giuffrida, GPL-3.0-or-later). Do this before installing anything.
    awk '
        BEGIN { split("cx16 lahf_lm popcnt pni sse4_1 sse4_2 ssse3 avx avx2 bmi1 bmi2 f16c fma abm movbe xsave", required) }
        $1 == "flags" {
            cpus++
            gsub(/[[:space:]]+/, " ")
            for (feature in required)
                if (!index(" " $0 " ", " " required[feature] " ")) missing = 1
        }
        END { exit (!cpus || missing) }
    ' /proc/cpuinfo || fail "Could not verify x86-64-v3 support on all CPU cores."
}

installed() {
    case "$ID" in
        fedora) rpm -q "$1" >/dev/null 2>&1 ;;
        ubuntu) [[ $(dpkg-query -W -f='${Status}' "$1" 2>/dev/null) == 'install ok installed' ]] ;;
        # pacman -Q can also find a package that provides this name.
        *) [[ $(pacman -Q "$1" 2>/dev/null) == "$1 "* ]] ;;
    esac
}

choose_channel() {
    local current='' previous='' reply
    if installed vela-git; then current=experimental; previous=vela-git
    elif installed vela; then current=beta; previous=vela
    fi

    echo "Vela installer on ${PRETTY_NAME:-$ID}"
    echo "You need Vulkan 1.4. Keep a working desktop or TTY available."
    if [[ $ID == ubuntu ]]; then
        echo "Enable the Ubuntu universe repository before continuing."
    fi
    if [[ -n $current ]]; then echo "Current channel: $current ($previous)"; fi
    echo
    echo "  1) Beta          Latest verified release (recommended)"
    echo "  2) Experimental  Latest development code, may build locally"
    echo "  q) Quit"
    while true; do
        read -r -p "Choose a channel [1/2/q]: " reply || fail "Cancelled."
        case "${reply,,}" in
            1|beta) channel=beta; package=vela; break ;;
            2|experimental) channel=experimental; package=vela-git; break ;;
            q|quit) exit 0 ;;
            *) echo "Enter 1 for Beta, 2 for Experimental, or q to quit." ;;
        esac
    done

    echo "Vela will use sudo to install $package and its dependencies."
    if [[ -n $current && $channel != "$current" ]]; then
        echo "Switching from $current to $channel replaces $previous with $package and may downgrade Vela."
        read -r -p "Type 'switch' to confirm: " reply && [[ $reply == switch ]] || fail "Cancelled."
    else
        read -r -p "Continue? [y/N] " reply || fail "Cancelled."
        case "${reply,,}" in
            y|yes) ;;
            *) fail "Cancelled." ;;
        esac
    fi
}

check_cosign() {
    local help
    help=$(cosign verify-blob-attestation --help 2>&1) &&
        [[ $help == *--bundle* && $help == *--type* && $help == *--certificate-github-workflow-sha* ]] ||
        fail "Cosign cannot verify Vela packages. Install a compatible Cosign from Sigstore and retry."
}

install_dependencies() {
    local -a extra=()
    if [[ $channel == experimental ]]; then
        case "$ID" in
            fedora) extra=(rpm-build dnf5-plugins) ;;
            ubuntu) ;; # vela-update resolves build dependencies with APT.
            *) extra=(base-devel) ;;
        esac
    elif [[ -z $file ]]; then
        extra=(cosign) # Arch's package manager supplies Cosign.
    elif command -v cosign >/dev/null; then
        check_cosign
    else
        echo "Downloading and checking Cosign @COSIGN_VERSION@ from Sigstore…"
        curl -q -fSL --progress-bar --proto '=https' --retry 2 --connect-timeout 10 --max-time 300 \
            -o "$work/$file" "https://github.com/sigstore/cosign/releases/download/v@COSIGN_VERSION@/$file"
        printf '%s  %s\n' "$checksum" "$work/$file" | sha256sum -c - || fail "Cosign checksum mismatch."
        extra=("$work/$file")
    fi

    echo "Installing dependencies for $channel…"
    case "$ID" in
        fedora) sudo dnf install git python3 util-linux "${extra[@]}" ;;
        ubuntu)
            sudo apt-get update
            sudo apt-get install git ca-certificates python3 util-linux "${extra[@]}"
            ;;
        *) sudo pacman -S --needed git python util-linux "${extra[@]}" ;;
    esac
    python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 13))' || fail "Vela requires Python 3.13 or newer."
    if [[ $channel == beta ]]; then check_cosign; fi
}

main() {
    (( EUID != 0 )) || fail "Run as your regular user. The installer will call sudo when needed."
    [[ -r /etc/os-release ]] || fail "Cannot identify your Linux distribution."
    . /etc/os-release

    local file='' checksum='' channel package manager
    case "${ID:-}:${VERSION_ID:-}" in
        arch:*|cachyos:*|endeavouros:*) manager=pacman ;;
        fedora:44|fedora:45)
            [[ ! -e /run/ostree-booted ]] || fail "Immutable Fedora variants are unsupported."
            manager=rpm
            file='@RPM_FILE@'
            checksum='@RPM_SHA256@'
            ;;
        ubuntu:26.10)
            manager=dpkg-query
            file='@DEB_FILE@'
            checksum='@DEB_SHA256@'
            ;;
        *) fail "Unsupported distribution. See https://velade.org/install/#other-distributions" ;;
    esac

    command -v "$manager" >/dev/null || fail "Cannot check installed packages without $manager."
    command -v sudo >/dev/null || fail "Install sudo first."
    check_system
    choose_channel

    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    install_dependencies

    local -a revision
    if [[ $channel == beta ]]; then
        echo "Downloading the released Vela updater (@BETA_TAG@)…"
        revision=(--depth 1 --revision refs/tags/@BETA_TAG@)
    else
        # The updater seeds its local mirror from the full development checkout.
        echo "Downloading Vela from main…"
        revision=(--branch main)
    fi
    git clone --progress "${revision[@]}" '@REPO@.git' "$work/vela"
    echo "Starting vela-update for $channel. If the recipe opens in less, press q to continue."
    sh "$work/vela/packaging/vela-update" --channel "$channel"
}

# Read the entire function before calling it. Only prompts and the installer
# read the terminal. Bash continues to read the script from its input pipe.
main </dev/tty
