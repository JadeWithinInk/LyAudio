#!/usr/bin/env bash
# Prints the version from desktop/pubspec.yaml; on a tag build it must match lyaudio-v<version>.
set -euo pipefail

pubspec="$(dirname "$0")/../desktop/pubspec.yaml"
version=$(tr -d '\r' <"$pubspec" | sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+$/\1/p')
if [[ -z "$version" ]]; then
  echo "::error::desktop/pubspec.yaml has no x.y.z+build version" >&2
  exit 1
fi
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" != "lyaudio-v$version" ]]; then
  echo "::error::Tag $GITHUB_REF_NAME does not match desktop/pubspec.yaml version $version" >&2
  exit 1
fi
echo "$version"
