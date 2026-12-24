#!/usr/bin/env bash
# Git repository and remote helpers for `git` skill scripts.

git_dir() {
  local dir
  dir="$(git rev-parse --git-dir 2>/dev/null)" || fail "Not inside a git repository."
  (cd "$dir" && pwd)
}

git_top_level() {
  git rev-parse --show-toplevel 2>/dev/null || fail "Not inside a git repository."
}

git_head_sha() {
  git rev-parse HEAD 2>/dev/null || fail "Failed to resolve HEAD commit."
}

git_current_branch() {
  local branch
  branch="$(git symbolic-ref --short HEAD 2>/dev/null)" || fail "Detached HEAD is not allowed. Checkout a named branch (<author>/<feature-name>)."
  printf '%s\n' "$branch"
}

validate_branch_name() {
  local branch="$1"
  case "$branch" in
    main|master|develop|dev|release|production)
      fail "Protected branch '${branch}' is not allowed. Create a '<author>/<feature-name>' branch."
      ;;
  esac
  if [[ ! "$branch" =~ ^[a-z0-9][a-z0-9-]*/[a-z0-9][a-z0-9-]*$ ]]; then
    fail "Invalid branch name '${branch}'. Expected '<author>/<feature-name>' with lowercase letters, digits, and hyphens."
  fi
}

has_origin_remote() {
  git remote get-url origin >/dev/null 2>&1
}

resolve_origin_repo() {
  local url
  url="$(git remote get-url origin 2>/dev/null || true)"
  [[ -n "$url" ]] || return 0
  url="${url%.git}"
  if [[ "$url" =~ ^[^@]+@[^:]+:([^/]+/[^/]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$url" =~ ^[a-zA-Z]+://[^/]+/([^/]+/[^/]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

resolve_origin_owner() {
  local repo
  repo="$(resolve_origin_repo)"
  [[ -n "$repo" ]] || return 0
  printf '%s\n' "${repo%%/*}"
}

resolve_repo_name() {
  local repo
  repo="$(resolve_origin_repo)"
  if [[ -n "$repo" ]]; then
    printf '%s\n' "${repo##*/}"
  else
    basename "$(git_top_level)"
  fi
}

is_github_origin() {
  local url
  url="$(git remote get-url origin 2>/dev/null || true)"
  [[ "$url" =~ (^|://|@)github\.com(/|:|$) ]]
}

resolve_base_ref() {
  local explicit="${1:-}"
  if [[ -n "$explicit" ]]; then
    git rev-parse --verify "$explicit" >/dev/null 2>&1 || fail "Base ref not found: ${explicit}"
    printf '%s\n' "$explicit"
    return 0
  fi
  if [[ -n "${BASE_REF:-}" ]] && git rev-parse --verify "$BASE_REF" >/dev/null 2>&1; then
    printf '%s\n' "$BASE_REF"
    return 0
  fi
  local candidate
  for candidate in origin/main origin/master main master; do
    if git rev-parse --verify "$candidate" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  fail "Could not resolve base ref (tried origin/main, origin/master, main, master). Pass --base."
}

check_working_tree_clean() {
  local status
  status="$(git status --porcelain --untracked-files=no)"
  if [[ -n "$status" ]]; then
    fail "Tracked working tree has uncommitted changes:
${status}"
  fi
}
