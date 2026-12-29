#!/usr/bin/env bash
#
# Fetches the Bun release that scripts/check-compat-bun.sh takes as its reference, the `bun`
# executable and its type definitions, the bun-types package, into a directory: <directory>/bun and
# <directory>/bun-types. The version is pinned, and each package is checked by its SHA-512, so
# every run compares with the same Bun. It installs nothing outside the directory and runs no
# package's own scripts. A bun of that version on the PATH is linked instead of fetched. The
# default directory is tmp/bun in the repository, which git ignores.
#

set -euo pipefail

#
# The Bun release, and the SHA-512 that npm's registry gives for each of its packages, in base64.
# To move to another release, change the version and take the five new ones from
# `npm view @oven/bun-linux-x64@<version> dist.integrity`, and so on for each package.
#
bun_version=1.4.5
integrity_types=ECHn+9dhL3wv0G6u0+7dQvrnaimXiRDxxerYBmhTaLyJEEuvTPWk2Fye3XIf5Y++JIIiHKfQw4Z7V5D8KuiXbg==
integrity_linux_x64=IWX9BELoGHAUtMonkeSaNaZwXzRk+oDw6Mk+HBFXd3KHYIBNBsIGRupMZPcgNoDbJpLu6gAJjIoIVPZtt1aJ1g==
integrity_linux_aarch64=4BXmsSKnjOrlGWqZV4x/oWa7AVoR+B6lCXddMzOAXBIm3t50eslg9wb66gmtW1AamEQ1l1CDvmmruysEhqOWMg==
integrity_darwin_x64=qkLPMGHZM9NI6CeHTWwVezzmlo6cC4Ta7yUAjYIWXS366qQcOlcp75t2uZyiuVRBMPS0h9qE0tCcvCHGaFqjJg==
integrity_darwin_aarch64=4MIFXHmctH2EhAxLXm2/qxNtv17dFtLJylvaOCsrgq6KSqHTs6eW5YSrJjRbJxYUJaR901fsN8JfZOa+CsWpWQ==
integrity_windows_x64=FNvply651vcE/GHgNWz6mZvhmkwBuu8Hw54oNzA+CQog+HW+542rXQmZqNHRkFxazD9L3xi+iTtvO3engAgJfw==

if [ "$#" -gt 1 ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "Usage: scripts/install-bun.sh [<directory>]" >&2
  echo "Fetches Bun $bun_version and its type definitions into <directory>." >&2
  echo "The default <directory> is tmp/bun in the repository." >&2
  exit 2
fi
for tool in curl tar sha512sum base64; do
  if ! command -v "$tool" > /dev/null; then
    echo "FAIL: Fetching Bun needs $tool, and $tool is not on the PATH. On macOS, sha512sum comes" \
      "with 'brew install coreutils'." >&2
    exit 1
  fi
done

repository_root=$(cd "$(dirname "$0")/.." && pwd)
directory=${1:-$repository_root/tmp/bun}
mkdir -p "$directory"
directory=$(cd "$directory" && pwd)

#
# Fetches one npm package at the pinned version, checks it, and unpacks it into a new folder.
#
#   $1  the package's name
#   $2  its SHA-512, in base64
#   $3  the folder to unpack it into, which is replaced
#
fetch_package() {
  local name=$1 integrity=$2 folder=$3
  local archive="$folder.tgz"
  echo "Fetching $name@$bun_version..."
  curl --fail --silent --show-error --location --retry 3 --output "$archive" \
    "https://registry.npmjs.org/$name/-/${name##*/}-$bun_version.tgz"
  local expected actual
  expected=$(printf '%s' "$integrity" | base64 -d | od -An -v -tx1 | tr -d ' \n')
  actual=$(sha512sum "$archive" | cut -d ' ' -f 1)
  if [ "$expected" != "$actual" ]; then
    rm -f "$archive"
    echo "FAIL: $name@$bun_version does not have the SHA-512 this script pins." >&2
    exit 1
  fi
  rm -rf "$folder"
  mkdir -p "$folder"
  tar -xzf "$archive" -C "$folder" --strip-components 1
  rm -f "$archive"
}

#
# Whether an executable is the pinned Bun.
#
has_version() {
  [ "$("$1" --version 2> /dev/null)" = "$bun_version" ]
}

if ! grep -q "\"version\": \"$bun_version\"" "$directory/bun-types/package.json" 2> /dev/null; then
  fetch_package bun-types "$integrity_types" "$directory/bun-types"
fi

if ! has_version "$directory/bun"; then
  if has_version bun; then
    ln -sf "$(command -v bun)" "$directory/bun"
  else
    case "$(uname -s)-$(uname -m)" in
      Linux-x86_64) platform=linux-x64 integrity=$integrity_linux_x64 ;;
      Linux-aarch64) platform=linux-aarch64 integrity=$integrity_linux_aarch64 ;;
      Darwin-x86_64) platform=darwin-x64 integrity=$integrity_darwin_x64 ;;
      Darwin-arm64) platform=darwin-aarch64 integrity=$integrity_darwin_aarch64 ;;
      MINGW*-x86_64 | MSYS*-x86_64 | CYGWIN*-x86_64)
        platform=windows-x64 integrity=$integrity_windows_x64
        ;;
      *)
        echo "FAIL: This script knows no Bun package for $(uname -s) on $(uname -m)." >&2
        exit 1
        ;;
    esac
    fetch_package "@oven/bun-$platform" "$integrity" "$directory/bun-package"
    if [ -f "$directory/bun-package/bin/bun.exe" ]; then
      # Windows runs only a file named .exe, and Git Bash finds it as $directory/bun.
      cp "$directory/bun-package/bin/bun.exe" "$directory/bun.exe"
    else
      ln -sf "$directory/bun-package/bin/bun" "$directory/bun"
    fi
  fi
  if ! has_version "$directory/bun"; then
    echo "FAIL: $directory/bun is not Bun $bun_version." >&2
    exit 1
  fi
fi
echo "Bun $bun_version is in $directory, with its type definitions in $directory/bun-types"
