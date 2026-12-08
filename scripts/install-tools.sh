#!/usr/bin/env bash
# Installs the external QA tools at the versions pinned in tools.lock.
#
# Usage: scripts/install-tools.sh [--check] [tool...]
#   --check  only report missing or mismatched tools; exit 1 if any.
#   tool...  limit to these tools (for example `ast-grep` in CI); the [bootstrap] tools are always
#            included because the others are installed through them.
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lock="${repo_dir}/tools.lock"
check_only=0
if [[ "${1:-}" == "--check" ]]; then
    check_only=1
    shift
fi
selected=("$@")

# True when the tool is selected (no selection means every tool) or a bootstrap tool.
wanted() {
    local section="$1" name="$2" choice
    if [[ "${section}" == "bootstrap" || ${#selected[@]} -eq 0 ]]; then
        return 0
    fi
    for choice in "${selected[@]}"; do
        [[ "${choice}" == "${name}" ]] && return 0
    done
    return 1
}

for choice in "${selected[@]}"; do
    if ! grep -qE "^${choice} = " "${lock}"; then
        echo "install-tools: ${choice} is not pinned in tools.lock" >&2
        exit 2
    fi
done

# Prints "section name version" for every pinned tool.
pins() {
    awk '
        /^\[/ { gsub(/[\[\]]/, ""); section = $0; next }
        /^[a-z]/ { gsub(/"/, "", $3); print section, $1, $3 }
    ' "${lock}"
}

# Version reported by an installed cargo tool, or empty.
installed_version() {
    local name="$1"
    cargo install --list | awk -v n="${name}" '$1 == n { gsub(/[v:]/, "", $2); print $2 }'
}

ensure_binstall() {
    local version="$1"
    if [[ "$(installed_version cargo-binstall)" == "${version}" ]]; then
        return
    fi
    local work
    work="$(mktemp -d)"
    trap 'rm -rf "${work}"' RETURN
    # The bootstrap binary is the release's static Linux build for this machine's architecture.
    local arch
    arch="$(uname -m)"
    if [[ "$(uname -s)" != Linux || ( "${arch}" != x86_64 && "${arch}" != aarch64 ) ]]; then
        echo "install-tools: the cargo-binstall bootstrap supports x86_64 and aarch64 Linux, not $(uname -s) ${arch}" >&2
        exit 2
    fi
    local url="https://github.com/cargo-bins/cargo-binstall/releases/download/v${version}/cargo-binstall-${arch}-unknown-linux-musl.tgz"
    curl --proto '=https' --tlsv1.2 -sSfL -o "${work}/binstall.tgz" "${url}"
    tar -xzf "${work}/binstall.tgz" -C "${work}"
    # Same strategy as [prebuilt]: never QuickInstall, and a source fallback (taken when the
    # release lookup times out) builds from the crate's own lockfile.
    "${work}/cargo-binstall" --no-confirm --locked --disable-strategies quick-install "cargo-binstall@${version}"
}

missing=0
while read -r section name version; do
    wanted "${section}" "${name}" || continue
    current="$(installed_version "${name}")"
    if [[ "${current}" == "${version}" ]]; then
        echo "ok        ${name} ${version}"
        continue
    fi
    if (( check_only )); then
        echo "MISSING   ${name} ${version} (installed: ${current:-none})"
        missing=1
        continue
    fi
    case "${section}" in
        bootstrap) ensure_binstall "${version}" ;;
        # Only the binaries a crate's own releases publish; without one, a source build. Never
        # QuickInstall, which serves third-party builds.
        prebuilt) cargo binstall --no-confirm --locked --disable-strategies quick-install "${name}@${version}" ;;
        source) cargo install --locked --force "${name}@${version}" ;;
        *) echo "unknown section ${section}" >&2; exit 2 ;;
    esac
done < <(pins | sort -s -k1,1)

exit "${missing}"
