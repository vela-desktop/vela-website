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
    [[ ${!#} == "$INSTALLED" ]] || exit 1
    if [[ $tool == dpkg-query ]]; then echo 'install ok installed'; else echo "$INSTALLED 0.2.0"; fi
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
  sh) [[ -f $1 && $1 == */packaging/vela-update && $2 == --channel ]] ;;
esac
MOCK
chmod +x mock
for tool in sudo curl git sha256sum sh uname python3 pacman rpm dpkg-query; do
  ln -s ../mock "bin/$tool"
done

flags='cx16 lahf_lm popcnt pni sse4_1 sse4_2 ssse3 avx avx2 bmi1 bmi2 f16c fma abm movbe xsave'
trap 'echo "Failed at line $LINENO"; cat output log >&2' ERR
# run DISTRO VERSION EXPECTED_CHANNEL_OR_OUTCOME [TERMINAL_INPUT] [LABEL]
run() {
  local status=0 input=${4:-'1\ny'}
  local details=${5:-${input//\\n/, }}
  echo "Testing $1${2:+ $2} ($3, $details${installed:+, from $installed}${fail:+, $fail failed})"
  printf 'ID=%s\nVERSION_ID=%s\n' "$1" "$2" > os-release
  printf 'flags : %s\nflags : %s\n' "$flags" "${cpu:-$flags}" > cpuinfo
  rm -f bin/cosign
  if [[ ${cosign:-} == installed ]]; then ln -s ../mock bin/cosign; fi
  # Bash must stop after installing, even with more input on the terminal.
  printf '%b\nexit 97\n' "$input" > tty
  : > log
  cat install.sh | env -i HOME="$tmp" PATH="$tmp/bin" TMPDIR="$tmp/work" TEST_UID="${uid:-1000}" \
    ARCH="${arch:-x86_64}" KERNEL="${kernel:-6.12.0}" INSTALLED="${installed:-}" FAIL="${fail:-}" \
    "$BASH" > output 2>&1 || status=$?
  [[ -z $(ls -A work) ]]
  case $3 in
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
  grep -q "^sh .*packaging/vela-update --channel $3$" log
  case $1 in
    fedora) grep -q '^sudo dnf install ' log ;;
    ubuntu) grep -q '^sudo apt-get install ' log ;;
    *) grep -q '^sudo pacman -S --needed ' log ;;
  esac
  if [[ $3 == beta ]]; then
    grep -Eq '^git clone .*--revision refs/tags/v0\.[0-9]+\.[0-9]+ ' log
    grep -q '^cosign verify-blob-attestation ' log
    [[ $(<log) != *base-devel* && $(<log) != *rpm-build* ]]
    if [[ ${cosign:-} == installed ]]; then
      [[ $(<log) != *'curl '* ]]
    elif [[ $1 == fedora || $1 == ubuntu ]]; then
      grep -q '^curl ' log
      grep -q '^sha256sum ' log
      grep -q '^sudo .*cosign' log
    fi
  else
    grep -q '^git clone .*--branch main ' log
    [[ $(<log) != *'curl '* && $(<log) != *cosign* ]]
    case $1 in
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
installed=vela run arch '' beta '1\ny'
installed=vela-git run fedora 45 experimental '2\ny'
installed=vela-git run arch '' reject '1\ny'
installed=vela-git run arch '' beta '1\nswitch'
installed=vela run fedora 44 reject '2\ny'
installed=vela run fedora 44 experimental 'Experimental\nswitch'
installed=vela-git run ubuntu 26.10 reject '1\ny'
installed=vela-git run ubuntu 26.10 beta 'BETA\nswitch'
run arch '' quit q
run arch '' reject '1\nn'
run arch '' reject '2\n'
run arch '' reject '\ny'
run arch '' reject 'unknown\ny'
run arch '' experimental 'unknown\n2\nyes'
run debian 13 reject
run ubuntu 26.04 reject
run fedora 43 reject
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
