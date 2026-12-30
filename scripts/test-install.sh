#!/usr/bin/env bash
# Offline smoke test of the actual file served after npm run build.
set -Eeuo pipefail

bash -n dist/install.sh
if grep -nE '@[A-Z0-9_]+@' dist/install.sh; then exit 1; fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Substitute the host files in a private copy. Give the installer only these
# tools on PATH, so no download, package manager or real sudo can run.
sed -e 's|/etc/os-release|$HOME/os-release|g' \
    -e 's|/run/ostree-booted|$HOME/ostree-booted|g' \
    -e 's|/proc/cpuinfo|$HOME/cpuinfo|g' \
    -e 's|/dev/tty|$HOME/tty|g' -e 's/EUID/TEST_UID/g' dist/install.sh > "$tmp/install.sh"
cd "$tmp"
mkdir bin work
for tool in awk ln mkdir mktemp rm; do ln -s "$(command -v "$tool")" "bin/$tool"; done
cat > mock <<'MOCK'
#!/bin/bash
tool=${0##*/}
case $tool in
  uname) if [[ $1 == -r ]]; then echo "$KERNEL"; else echo "$ARCH"; fi; exit ;;
  pacman|rpm|dpkg-query)
    if [[ $tool == rpm && $1 == --eval ]]; then echo "$FEDORA_RELEASE"; exit; fi
    name=${!#}
    case "$tool" in
      pacman)
        # Another process installs Experimental while the prompt is open or Git runs.
        if [[ $CHANGE == prompt && -f $HOME/queried ]] ||
           [[ $CHANGE == clone && $(<"$HOME/log") == *'git clone '* ]]; then
          PACMAN_PACKAGES=vela-git
        fi
        if [[ $name == vela-git ]]; then : > "$HOME/queried"; fi
        if [[ " $PACMAN_PACKAGES " == *" $name "* ]]; then echo "$name 0.2.0"
        elif [[ $name == vela && $PACMAN_PACKAGES == vela-git ]]; then echo "vela-git 0.2.0" # provides vela
        else exit 1
        fi ;;
      rpm)
        [[ " $RPM_PACKAGES " == *" $name "* ]] || exit 1
        if [[ $2 == --qf ]]; then echo "$name"; else echo "$name-0.2.0-1"; fi ;;
      dpkg-query)
        [[ " $DEB_PACKAGES " == *" $name "* ]] || exit 1
        if [[ $2 == *'${Package}'* ]]; then printf '%s\t' "$name"; fi
        echo "$DEB_STATUS" ;;
    esac
    exit ;;
esac
echo "$tool $*" >> "$HOME/log"
[[ $tool != "$FAIL" ]] || exit 42
case $tool in
  sudo) if [[ $* == *cosign* ]]; then ln -sf ../mock "$HOME/bin/cosign"; fi ;;
  cosign)
    [[ $* == 'verify-blob-attestation --help' ]] || exit 1
    echo '--bundle --type --certificate-github-workflow-sha' ;;
  python3) [[ $1 == -I && $2 == -c ]] ;;
  curl) [[ ${!#} == https://github.com/sigstore/cosign/releases/download/v*/cosign* ]] ;;
  git) [[ ${!#} == "$TMPDIR"/* ]] && mkdir -p "${!#}/packaging" && : > "${!#}/packaging/vela-update" ;;
  sha256sum)
    read -r hash file
    [[ $hash =~ ^[0-9a-f]{64}$ && $file == "$TMPDIR"/*/cosign* ]] ;;
  sh)
    echo "expected ${VELA_EXPECTED_PACKAGE:-unset}" >> "$HOME/log"
    [[ -f $1 && $1 == */packaging/vela-update && $2 == --channel ]] ;;
esac
MOCK
chmod +x mock
for tool in sudo curl git sha256sum sh uname python3 pacman rpm dnf dpkg-query apt-get; do
  ln -s ../mock "bin/$tool"
done

flags='cx16 lahf_lm popcnt pni sse4_1 sse4_2 ssse3 avx avx2 bmi1 bmi2 f16c fma abm movbe xsave'
trap 'echo "Failed at line $LINENO"; cat output log >&2' ERR
# run DISTRO VERSION EXPECTED_CHANNEL_OR_OUTCOME [TERMINAL_INPUT] [LABEL]
run() {
  local status=0 input=${4:-'1\ny'}
  local details=${5:-${input//\\n/, }}
  echo "Testing $1${2:+ $2} ($3, $details${pacman:+, pacman $pacman}${rpm:+, rpm $rpm}${deb:+, dpkg $deb}${fail:+, $fail failed})"
  printf 'ID=%s\nVERSION_ID=%s\n' "$1" "$2" > os-release
  printf 'flags : %s\nflags : %s\n' "$flags" "${cpu:-$flags}" > cpuinfo
  rm -f bin/cosign queried
  if [[ ${cosign:-} == installed ]]; then ln -s ../mock bin/cosign; fi
  # Bash must stop after installing, even with more input on the terminal.
  if [[ $input == EOF ]]; then
    : > ./tty
  else
    printf '%b\nexit 97\n' "$input" > ./tty
  fi
  : > log
  cat install.sh | env -i HOME="$tmp" PATH="$tmp/bin" TMPDIR="$tmp/work" TEST_UID="${uid:-1000}" \
    TERM=xterm CHANGE="${change:-}" FEDORA_RELEASE="${release:-}" \
    ARCH="${arch:-x86_64}" KERNEL="${kernel:-6.12.0}" \
    PACMAN_PACKAGES="${pacman:-}" RPM_PACKAGES="${rpm:-}" DEB_PACKAGES="${deb:-}" \
    DEB_STATUS="${deb_status:-install ok installed}" FAIL="${fail:-}" \
    "$BASH" > output 2>&1 || status=$?
  [[ -z $(ls -A work) ]]
  local family=${target:-$1}
  if [[ -n ${target:-} ]]; then
    grep -Fq 'WARNING: Unsupported distribution' output
    grep -Fq 'at your own risk' output
    [[ $(<output) != *$'\033['* ]]  # redirected diagnostics are plain text
    [[ $input != EOF || $(<output) != *'Vela installer on '* ]]
  fi
  if [[ -z ${target:-} && $3 != reject ]]; then
    [[ $(<output) != *'WARNING: Unsupported distribution'* ]]
  fi
  case $3 in
    changed)
      [[ $status != 0 && $(<log) != *'vela-update'* ]]
      grep -Fq 'installed package changed' output
      if [[ $change == prompt ]]; then [[ ! -s log ]]; else grep -q '^git clone ' log; fi
      return ;;
    conflict)
      [[ $status != 0 && ! -s log ]]
      grep -Eq 'Resolve the package (family )?conflict' output
      return ;;
    reject) [[ $status != 0 && ! -s log ]]; return ;;
    quit) [[ $status == 0 && ! -s log ]]; return ;;
    failed)
      (( status != 0 ))
      grep -q "^$fail " log
      if [[ $fail != sh ]]; then [[ $(<log) != *'vela-update'* ]]; fi
      if [[ $fail == sha256sum || $fail == curl || $fail == cosign ]]; then
        [[ $(<log) != *'sudo '* ]]
      fi
      return ;;
  esac
  (( status == 0 ))
  grep -Fq ' https://github.com/vela-desktop/vela.git ' log
  [[ $(grep -c '^sh ' log) == 1 ]]
  grep -Fxq "expected ${expected:-${pacman:-${rpm:-${deb:-none}}}}" log
  grep -q "^sh .*packaging/vela-update --channel $3${target:+ --allow-unsupported=$target}$" log
  case $family in
    fedora) grep -q '^sudo dnf install ' log ;;
    ubuntu) grep -q '^sudo apt-get install ' log ;;
    *) grep -q '^sudo pacman -S --needed ' log ;;
  esac
  if [[ $3 == beta ]]; then
    if [[ -n ${target:-} ]]; then
      grep -q '^git clone .*--depth 1 --branch main ' log
    else
      grep -Eq '^git clone .*--revision refs/tags/v0\.[0-9]+\.[0-9]+ ' log
    fi
    grep -q '^cosign verify-blob-attestation ' log
    [[ $(<log) != *base-devel* && $(<log) != *rpm-build* ]]
    if [[ ${cosign:-} == installed ]]; then
      [[ $(<log) != *'curl '* ]]
    elif [[ $family == fedora || $family == ubuntu ]]; then
      grep -q '^curl ' log
      grep -q '^sha256sum ' log
      grep -q '^sudo .*cosign' log
    fi
  else
    grep -q '^git clone .*--branch main ' log
    [[ $(<log) != *'curl '* && $(<log) != *cosign* ]]
    case $family in
      fedora) grep -q 'rpm-build.*dnf5-plugins' log ;;
      ubuntu) ;;
      *) grep -q 'base-devel' log ;;
    esac
  fi
}

for channel in beta experimental; do
  for id in arch cachyos endeavouros; do run "$id" '' "$channel" "$channel\ny"; done
  for version in 44 45; do run fedora "$version" "$channel" "$channel\ny"; done
  run ubuntu 26.10 "$channel" "$channel\ny"
done
pacman=vela run arch '' beta '1\ny'
rpm=vela-git run fedora 45 experimental '2\ny'
pacman=vela-git run arch '' reject '1\ny'
pacman=vela-git run arch '' beta '1\nswitch'
rpm=vela run fedora 44 reject '2\ny'
rpm=vela run fedora 44 experimental 'Experimental\nswitch'
deb=vela-git run ubuntu 26.10 reject '1\ny'
deb=vela-git run ubuntu 26.10 beta 'BETA\nswitch'
run arch '' quit q
run arch '' reject '1\nn'
run arch '' reject '2\n'
run arch '' reject '\ny'
run arch '' reject 'unknown\ny'
run arch '' experimental 'unknown\n2\nyes'
run debian 13 reject
run ubuntu 26.04 reject
run fedora 43 reject
# The target is a separate, one-time acknowledgement, before sudo or downloads.
for reply in '\n' n yes invalid; do target=arch run unknown '' reject "$reply\n1\ny"; done
target=arch run unknown '' reject EOF
target=arch run unknown '' quit 'arch\nq'
target=arch run unknown '' reject 'arch\n1\nn'
for channel in beta experimental; do
  target=arch run unknown '' "$channel" "arch\n$channel\ny"
  target=ubuntu run debian 13 "$channel" "ubuntu\n$channel\ny"
  target=fedora release=45 run derivative 1 "$channel" "fedora\n$channel\ny"
done
target=ubuntu run ubuntu 26.04 beta 'ubuntu\n1\ny'
target=ubuntu run ubuntu 26.04 reject 'arch\n1\ny'
target=fedora release=43 run fedora 43 reject 'fedora\n1\ny'
target=fedora release=45 run fedora 43 experimental 'fedora\n1\n2\ny'
target=fedora run derivative 45 experimental 'fedora\n1\n2\ny'
target=arch pacman=vela run unknown '' reject 'arch\n2\ny'
target=arch pacman=vela run unknown '' experimental 'arch\n2\nswitch'
# Recheck before sudo and again before invoking the updater, including older Beta tags.
change=prompt pacman=vela run arch '' changed '1\ny'
change=clone run arch '' changed '1\ny'
change=clone target=arch run unknown '' changed 'arch\n1\ny'
# A target choice cannot hide an existing package from another database.
target=ubuntu pacman=vela run unknown '' conflict 'ubuntu\n2\ny'
target=arch rpm=vela-git run unknown '' conflict 'arch\n1\ny'
target=fedora release=45 deb=vela run unknown '' conflict 'fedora\n1\ny'
target=arch pacman=vela rpm=vela run unknown '' conflict 'arch\n1\ny'
target=arch pacman=vela deb=vela-git run unknown '' conflict 'arch\n2\nswitch'
target=ubuntu deb='vela vela-git' run unknown '' conflict 'ubuntu\n2\ny'
rpm=vela run arch '' conflict '1\ny'
deb=vela-git deb_status='hold ok installed' run fedora 44 conflict '1\ny'
deb=vela deb_status='purge ok installed' run arch '' conflict '1\ny'
deb=vela-git deb_status='install ok unpacked' run arch '' conflict '2\ny'
deb=vela-git deb_status='unknown ok not-installed' expected=none run arch '' beta '1\ny'
deb=vela deb_status='deinstall ok config-files' expected=none run arch '' beta '1\ny'
# With other tools idle the current package still determines switch confirmation.
target=ubuntu deb=vela-git run unknown '' reject 'ubuntu\n1\ny'
target=ubuntu deb=vela-git run unknown '' beta 'ubuntu\n1\nswitch'
target=fedora release=44 rpm=vela run unknown '' reject 'fedora\n2\ny'
target=fedora release=44 rpm=vela run unknown '' experimental 'fedora\n2\nswitch'
target=ubuntu fail=sha256sum run debian 13 failed 'ubuntu\n1\ny'
target=arch cpu="${flags/avx2/}" run unknown '' reject 'arch\n1\ny'
rm bin/apt-get
target=arch deb=vela run unknown '' conflict 'arch\n1\ny'
target=ubuntu run debian 13 reject 'ubuntu\n1\ny'
rm bin/pacman bin/dnf
run unknown '' reject 'arch\n1\ny'
grep -q 'No usable package manager' output
for tool in pacman dnf apt-get; do ln -s ../mock "bin/$tool"; done
arch=aarch64 run arch '' reject '' aarch64
kernel=6.4.0 run arch '' reject '' 'old kernel'
cpu="${flags/avx2/}" run arch '' reject '' 'one CPU without AVX2'
uid=0 run arch '' reject '' root
cosign=installed run fedora 44 beta '' 'existing Cosign'
cosign=installed fail=cosign run ubuntu 26.10 failed
fail=sha256sum run fedora 44 failed
fail=sha256sum run ubuntu 26.10 failed
for tool in curl sudo python3 git sh; do fail="$tool" run fedora 44 failed; done
touch ostree-booted
run fedora 45 reject '' ostree
run derivative 45 reject 'fedora\n2\ny' ostree
