#!/usr/bin/env bash
set -euo pipefail

usage="usage: report-issue.sh [--once] <title> <body-file>"
once=false
if [ "${1:-}" = --once ]; then
  once=true
  shift
fi
export TITLE="${1:?$usage}"
body="${2:?$usage}"

find_issue() {
  gh issue list --state "$1" --author 'github-actions[bot]' --limit 200 --json number,title --jq 'map(select(.title == env.TITLE)) | .[0].number // empty'
}

if [ "$once" = true ]; then
  [ -n "$(find_issue all)" ] || gh issue create --title "$TITLE" --body-file "$body"
  exit 0
fi
existing="$(find_issue open)"
if [ -n "$existing" ]; then
  gh issue comment "$existing" --body-file "$body"
else
  gh issue create --title "$TITLE" --body-file "$body"
fi
