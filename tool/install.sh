#!/bin/sh
# Install the complete Wayfinder runtime with OKF and Profile validation.
# No Dart SDK, GitHub credentials or administrator privileges are required.
set -eu
fail() { printf 'wayfinder install: %s\n' "$*" >&2; exit 1; }
# The default is the newest stable Wayfinder release. WAYFINDER_VERSION selects
# another published release; CI and `wayfinder update` use it to pin a version.
version="${WAYFINDER_VERSION:-}"
skills="${WAYFINDER_SKILLS:-all}"
case "$skills" in
  all|claude|agents|none) ;;
  *) fail 'WAYFINDER_SKILLS must be all, claude, agents or none.' ;;
esac
install_dir="${WAYFINDER_INSTALL_DIR:-$HOME/.local/bin}"
runtime_root="${WAYFINDER_INSTALL_ROOT:-$HOME/.local/share/wayfinder-runtime}"
# Name the detected platform, so an unsupported machine is never confused with
# a failed detection, and install.ps1 reports its architecture the same way.
machine="$(uname -s)-$(uname -m)"
case "$machine" in
  Darwin-arm64) platform=macos-arm64 ;;
  Linux-x86_64) platform=linux-x64 ;;
  *) fail "$machine has no prebuilt Wayfinder bundle; macOS Apple Silicon and Linux x64 have one. See the installation guide." ;;
esac
case "$install_dir:$runtime_root" in
  /*:/*) ;;
  *) fail 'Installation directories must be absolute paths.' ;;
esac
for command in curl tar mktemp; do
  command -v "$command" >/dev/null 2>&1 || fail "Required command is missing: $command"
done
if [ -z "$version" ]; then
  # GitHub's latest-release page redirects to its tag. The web redirect avoids
  # the API's per-address rate limit; only application releases may be latest.
  latest="$(curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o /dev/null \
    -w '%{url_effective}' https://github.com/btwld/wayfinder/releases/latest)" ||
    fail 'Could not find the latest release; set WAYFINDER_VERSION.'
  case "$latest" in
    */releases/tag/wayfinder-v[0-9]*.[0-9]*.[0-9]*) version="${latest##*/wayfinder-v}" ;;
    *) fail 'The latest release is not a Wayfinder release; set WAYFINDER_VERSION.' ;;
  esac
  # Only a stable version is resolved automatically, matching install.ps1. A
  # prerelease is installable, but WAYFINDER_VERSION has to name it.
  case "$version" in
    *[!0-9.]*) fail 'The latest release is not a stable Wayfinder release; set WAYFINDER_VERSION.' ;;
  esac
fi
case "$version" in
  *[!0-9A-Za-z.-]*) fail 'WAYFINDER_VERSION must be a published release version.' ;;
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) fail 'WAYFINDER_VERSION must be a published release version.' ;;
esac
release_root="https://github.com/btwld/wayfinder/releases/download/wayfinder-v$version"
hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1
  else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}
verify_contents() {
  (cd "$1" && if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c SHA256SUMS >/dev/null
  else shasum -a 256 -c SHA256SUMS >/dev/null; fi)
}
mkdir -p "$runtime_root" "$install_dir"
# Keep the spelling passed to the Dart manager canonical, including macOS
# temporary directories whose system path starts at /private/var.
if [ -L "$runtime_root" ] || [ -L "$install_dir" ]; then
  fail 'Installation directories cannot be links.'
fi
original_root="$runtime_root"
runtime_root="$(cd "$runtime_root" && pwd -P)"
install_dir="$(cd "$install_dir" && pwd -P)"
target="$install_dir/wayfinder"
check_target() {
  if [ -e "$target" ] || [ -L "$target" ]; then
    if [ ! -L "$target" ] || [ -d "$target" ]; then
      fail "$target already exists; choose another WAYFINDER_INSTALL_DIR."
    fi
    case "$(readlink "$target")" in
      "$runtime_root"/*/bin/wayfinder|"$original_root"/*/bin/wayfinder) ;;
      *) fail "$target belongs to another installation; choose another WAYFINDER_INSTALL_DIR." ;;
    esac
  fi
}
check_target
stage="$(mktemp -d "$runtime_root/.install.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
asset="wayfinder-$platform.tar.gz"
printf 'Downloading Wayfinder %s for %s...\n' "$version" "$platform"
curl --proto '=https' --tlsv1.2 -fsSL --retry 3 "$release_root/$asset" -o "$stage/$asset"
curl --proto '=https' --tlsv1.2 -fsSL --retry 3 "$release_root/$asset.sha256" -o "$stage/checksum"
expected="$(cut -d ' ' -f 1 "$stage/checksum")"
[ "${#expected}" -eq 64 ] || fail 'Invalid release checksum.'
[ "$(hash_file "$stage/$asset")" = "$expected" ] || fail 'Release checksum mismatch.'
mkdir "$stage/bundle"
tar -xzf "$stage/$asset" -C "$stage/bundle"
verify_contents "$stage/bundle" || fail 'Bundle contents failed verification.'
[ "$("$stage/bundle/bin/wayfinder" --version)" = "wayfinder $version" ] || fail 'Unexpected application version.'
stage_name="$(basename "$stage")"
id="$version-$stage_name"
destination="$runtime_root/$id"
manager="${WAYFINDER_RUNTIME_MANAGER:-}"
if [ -f "$stage/bundle/install/runtime-protocol" ]; then
  # Run outside the directory being activated. Windows also needs this to
  # avoid moving an executable that's currently mapped.
  mkdir "$stage/manager"
  cp -R "$stage/bundle/bin" "$stage/bundle/lib" "$stage/manager/"
  manager="$stage/manager/bin/wayfinder"
elif [ -z "$manager" ] && [ -f "$target" ]; then
  active="$(readlink "$target")"
  if [ -f "${active%/bin/wayfinder}/install/runtime-protocol" ]; then manager="$active"; fi
fi
if [ -n "$manager" ]; then
  "$manager" --activate-runtime "$runtime_root" "$stage_name" "$id" "$skills" "$install_dir"
else
  # Public scripts can still install releases that predate runtime management.
  [ ! -e "$runtime_root/.wayfinder-activations.json" ] ||
    fail 'Use wayfinder update --version from a retained managed runtime to install this older release.'
  check_target
  mv "$stage/bundle" "$destination"
  link_stage="$(mktemp -d "$install_dir/.wayfinder-link.XXXXXXXX")"
  trap 'rm -rf "$stage" "$link_stage"' EXIT
  ln -s "$destination/bin/wayfinder" "$link_stage/wayfinder"
  printf '%s\n' "$install_dir" > "$stage/install-dir.txt"
  mv -f "$stage/install-dir.txt" "$runtime_root/install-dir.txt"
  mv -f "$link_stage/wayfinder" "$target"
  if [ "$skills" != none ] && [ -d "$destination/skills" ]; then
    "$destination/bin/wayfinder" skills install --agent="$skills" ||
      printf 'wayfinder install: skills were not installed; run wayfinder skills install.\n' >&2
  fi
fi
printf 'Installed Wayfinder %s in %s\n' "$version" "$install_dir"
case ":$PATH:" in
  *":$install_dir:"*) ;;
  *) printf 'Add %s to PATH, then open a new terminal.\n' "$install_dir" ;;
esac
