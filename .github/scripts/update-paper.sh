#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
output="${GITHUB_OUTPUT:-/dev/null}"
report() {
  echo "$1=$2" >> "$output"
  echo "$1=$2"
}

current="$(grep '^paperRef=' gradle.properties | cut -d= -f2 | tr -d '[:space:]')"
mc="$(grep '^mcVersion=' gradle.properties | cut -d= -f2 | tr -d '[:space:]')"
mc_of() {
  gh api "repos/PaperMC/Paper/contents/gradle.properties?ref=$1" --jq .content | base64 -d | grep '^mcVersion=' | cut -d= -f2 | tr -d '[:space:]'
}
report current "$current"
main="$(gh api repos/PaperMC/Paper/commits/main --jq .sha)"
main_mc="$(mc_of "$main")"
if [[ ! "$main_mc" =~ ^[0-9A-Za-z.-]+$ ]]; then
  echo "Unexpected mcVersion on Paper main" >&2
  exit 1
fi
report main "$main"
report main_mc "$main_mc"
if [ "$main_mc" != "$mc" ]; then
  report new_minecraft true
fi

latest="${1:-}"
if [ -z "$latest" ]; then
  if [ "$main_mc" = "$mc" ]; then
    latest="$main"
  else
    latest="$(gh api "repos/PaperMC/Paper/git/matching-refs/heads/ver/$mc" --jq ".[] | select(.ref == \"refs/heads/ver/$mc\") | .object.sha")"
  fi
fi
if [ -z "$latest" ]; then
  report status no-version-branch
  exit 0
fi
report latest "$latest"

if [ "$latest" = "$current" ]; then
  report status up-to-date
  exit 0
fi
latest_mc="$(mc_of "$latest")"
if [ "$latest_mc" != "$mc" ]; then
  echo "Paper $latest is for Minecraft $latest_mc, not $mc" >&2
  report status wrong-minecraft
  exit 1
fi

sed -i.bak "s/^paperRef=.*/paperRef=$latest/" gradle.properties && rm gradle.properties.bak
if ! ./gradlew applyAllPatches --stacktrace > update-apply.log 2>&1; then
  report status apply-failed
  exit 1
fi
if ! ./gradlew rebuildAllServerPatches > update-rebuild.log 2>&1; then
  report status rebuild-failed
  exit 1
fi
if ! ./gradlew :kirigami-server:createPaperclipJar --stacktrace > update-build.log 2>&1; then
  report status build-failed
  exit 1
fi
report status updated
