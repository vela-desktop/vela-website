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

choose_unsupported_target() {
    local warning="WARNING: Unsupported distribution (${PRETTY_NAME:-${ID:-unknown}})."
    local -a choices=()
    if [[ -t 2 && ${TERM:-} != dumb && -z ${NO_COLOR:-} ]]; then
        printf '\033[1;31m%s\033[0m\n' "$warning" >&2
    else
        printf '%s\n' "$warning" >&2
    fi
    echo "Incompatible packages can break your desktop or prevent future updates." >&2
    echo "This choice applies once. Run the installer again for updates." >&2
    echo "For a manual build, see https://velade.org/install/#other-distributions" >&2

    # A package manager on PATH is not proof of compatibility. Let the user
    # explicitly choose the target, even when only one is available.
    if [[ $ID != ubuntu && $ID != fedora ]] && command -v pacman >/dev/null; then
        choices+=(arch)
        echo "  arch    Arch Linux packages (pacman)" >&2
    fi
    if [[ $ID != ubuntu ]] && command -v rpm >/dev/null && command -v dnf >/dev/null; then
        choices+=(fedora)
        echo "  fedora  Fedora RPMs (DNF)" >&2
    fi
    if [[ $ID != fedora ]] && command -v dpkg-query >/dev/null && command -v apt-get >/dev/null; then
        choices+=(ubuntu)
        echo "  ubuntu  Ubuntu 26.10 packages (APT)" >&2
    fi
    (( ${#choices[@]} )) || fail "No usable package manager found."
    printf 'Type a listed name to continue at your own risk, or press Enter to cancel: ' >&2
    read -r target || fail "Cancelled."
    local choice
    for choice in "${choices[@]}"; do
        if [[ $target == "$choice" ]]; then return; fi
    done
    fail "Cancelled."
}

installed() {
    local db=$1 name=$2
    # Match the package's own name. In particular, vela-git provides vela.
    case "$db" in
        pacman) pacman -Q "$name" 2>/dev/null |
            awk -v name="$name" '$1 == name { found=1 } END { exit !found }' ;;
        rpm) rpm -q --qf '%{NAME}\n' "$name" 2>/dev/null |
            awk -v name="$name" '$0 == name { found=1 } END { exit !found }' ;;
        dpkg-query) dpkg-query -W -f='${Package}\t${Status}\n' "$name" 2>/dev/null |
            awk -F '\t' -v name="$name" '
                $1 == name && $2 !~ / (not-installed|config-files)$/ { found=1 }
                END { exit !found }' ;;
    esac
}

installed_package() {
    local found='' db name
    command -v "$manager" >/dev/null || fail "Cannot check installed packages without $manager."
    # Query every available database, even if its installer is missing.
    # A different target must never hide an existing channel from the prompt.
    for db in pacman rpm dpkg-query; do
        command -v "$db" >/dev/null || continue
        for name in vela vela-git; do
            installed "$db" "$name" || continue
            [[ $db == "$manager" ]] ||
                fail "$db already manages $name. Resolve the package family conflict before installing."
            [[ -z $found ]] ||
                fail "Both vela and vela-git are installed. Resolve the package conflict before installing."
            found=$name
        done
    done
    printf '%s' "$found"
}

check_package_unchanged() {
    local found
    found=$(installed_package)
    [[ $found == "$previous" ]] || fail "The installed package changed. Run the installer again."
}

choose_channel() {
    local current='' reply options='1/2/q'
    case "$previous" in
        vela) current=beta ;;
        vela-git) current=experimental ;;
    esac

    echo "Vela installer on ${PRETTY_NAME:-${ID:-unknown}}"
    echo "You need Vulkan 1.4. Keep a working desktop or TTY available."
    if [[ $ID == ubuntu ]]; then
        echo "Enable the Ubuntu universe repository before continuing."
    fi
    if [[ -n $current ]]; then echo "Current channel: $current ($previous)"; fi
    echo
    if [[ $beta_available == yes ]]; then
        echo "  1) Beta          Latest verified release (recommended)"
    else
        options='2/q'
        echo "  Beta is unavailable without a matching Fedora 44 or 45 RPM."
    fi
    echo "  2) Experimental  Latest development code, may build locally"
    echo "  q) Quit"
    while true; do
        read -r -p "Choose a channel [$options]: " reply || fail "Cancelled."
        case "${reply,,}" in
            1|beta)
                if [[ $beta_available == no ]]; then
                    echo "No matching Beta RPM. Enter 2 for Experimental or q to quit."
                    continue
                fi
                channel=beta; package=vela; break ;;
            2|experimental) channel=experimental; package=vela-git; break ;;
            q|quit) exit 0 ;;
            *) echo "Enter a listed channel number or q to quit." ;;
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
        case "$target" in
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
    case "$target" in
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
    ID='' VERSION_ID='' PRETTY_NAME=''
    . /etc/os-release
    [[ ! -e /run/ostree-booted ]] || fail "This installer cannot modify an OSTree system."

    local file='' checksum='' channel package previous manager target beta_available=yes
    local -a override=()
    case "$ID:$VERSION_ID" in
        arch:*|cachyos:*|endeavouros:*) target=arch ;;
        fedora:44|fedora:45|ubuntu:26.10) target=$ID ;;
        *)
            choose_unsupported_target
            override=("--allow-unsupported=$target")
            if [[ $target == fedora ]]; then
                # Never substitute a different release's RPM.
                local release
                release=$(rpm --eval '%{?fedora}' 2>/dev/null) || release=''
                if [[ $ID == fedora || ( $release != 44 && $release != 45 ) ]]; then
                    beta_available=no
                fi
            fi ;;
    esac
    case "$target" in
        arch) manager=pacman ;;
        fedora)
            manager=rpm
            file='@RPM_FILE@'
            checksum='@RPM_SHA256@'
            ;;
        ubuntu)
            manager=dpkg-query
            file='@DEB_FILE@'
            checksum='@DEB_SHA256@'
            ;;
    esac

    command -v sudo >/dev/null || fail "Install sudo first."
    check_system
    previous=$(installed_package)
    choose_channel
    check_package_unchanged

    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    install_dependencies

    local -a revision
    if [[ $channel == beta && ${#override[@]} == 0 ]]; then
        echo "Downloading the released Vela updater (@BETA_TAG@)…"
        revision=(--depth 1 --revision refs/tags/@BETA_TAG@)
    elif [[ $channel == beta ]]; then
        # Older tagged updaters predate --allow-unsupported. Only the updater
        # comes from main. Beta still verifies the signed release package.
        echo "Downloading the Vela updater from main for the signed Beta release…"
        revision=(--depth 1 --branch main)
    else
        # The updater seeds its local mirror from the full development checkout.
        echo "Downloading Vela from main…"
        revision=(--branch main)
    fi
    git clone --progress "${revision[@]}" '@REPO@.git' "$work/vela"
    # Older Beta tags cannot verify the expected package under the update lock.
    check_package_unchanged
    echo "Starting vela-update for $channel. If the recipe opens in less, press q to continue."
    VELA_EXPECTED_PACKAGE="${previous:-none}" sh "$work/vela/packaging/vela-update" --channel "$channel" "${override[@]}"
}

# Read the entire function before calling it. Only prompts and the installer
# read the terminal. Bash continues to read the script from its input pipe.
main </dev/tty
