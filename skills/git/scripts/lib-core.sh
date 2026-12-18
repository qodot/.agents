#!/usr/bin/env bash
# Core utilities for `git` skill scripts (Bash 3.2+ compatible).

MAX_COMMIT_LINES=99
MAX_BRANCH_COMMITS=4
GH_BIN="${GH_BIN:-gh}"
STAMP_FILENAME="git-review-stamp.json"

fail() {
  local msg="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg error "$msg" '{ok: false, error: $error}' >&2
  else
    printf '{"ok": false, "error": "%s"}\n' "${msg//\"/\\\"}" >&2
  fi
  exit 1
}

require_arg() {
  local opt="$1"
  local argc="$2"
  (( argc >= 2 )) || fail "Option ${opt} requires a value."
}

ensure_jq() {
  if command -v jq >/dev/null 2>&1; then
    return 0
  fi
  printf '[git-skill] jq not found; attempting automatic installation...\n' >&2
  if command -v brew >/dev/null 2>&1; then
    brew install jq >&2 || fail "Failed to install jq via Homebrew."
  elif command -v apt-get >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      (apt-get update -qq && apt-get install -y -qq jq) >&2 || fail "Failed to install jq via apt-get."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      (sudo -n apt-get update -qq && sudo -n apt-get install -y -qq jq) >&2 || fail "Failed to install jq via sudo apt-get."
    else
      fail "jq is required. Run: sudo apt-get install -y jq"
    fi
  elif command -v dnf >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      dnf install -y -q jq >&2 || fail "Failed to install jq via dnf."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo -n dnf install -y -q jq >&2 || fail "Failed to install jq via sudo dnf."
    else
      fail "jq is required. Run: sudo dnf install -y jq"
    fi
  elif command -v apk >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      apk add --no-cache jq >&2 || fail "Failed to install jq via apk."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo -n apk add --no-cache jq >&2 || fail "Failed to install jq via sudo apk."
    else
      fail "jq is required. Run: sudo apk add jq"
    fi
  else
    fail "jq is required but no supported package manager was found."
  fi
  command -v jq >/dev/null 2>&1 || fail "jq installation finished but jq is still not on PATH."
}

stamp_path() {
  local dir
  dir="$(git_dir)" || exit 1
  printf '%s/%s\n' "$dir" "$STAMP_FILENAME"
}

run_gh() {
  command -v "$GH_BIN" >/dev/null 2>&1 || fail "gh CLI not found on PATH (${GH_BIN})."
  "$GH_BIN" "$@"
}
