#!/usr/bin/env bash
# Git repository and remote helpers for `git` skill scripts.

git_dir() {
  local dir
  dir="$(git rev-parse --git-dir 2>/dev/null)" || fail "Not inside a git repository."
  (CDPATH= cd -P -- "$dir" && pwd -P)
}

git_common_dir() {
  local dir
  dir="$(git rev-parse --git-common-dir 2>/dev/null)" || fail "Not inside a git repository."
  (CDPATH= cd -P -- "$dir" && pwd -P)
}

worktree_meta_path() {
  printf '%s/git-worktree-origin.json\n' "$(git_dir)"
}

write_worktree_meta() {
  local gdir="$1"
  local branch="$2"
  local base_ref="$3"
  local base_sha="$4"
  local worktree_path="$5"
  local last_pushed_sha="${6:-}"
  jq -n \
    --arg branch "$branch" \
    --arg base_ref "$base_ref" \
    --arg base_sha "$base_sha" \
    --arg worktree_path "$worktree_path" \
    --arg last_pushed_sha "$last_pushed_sha" \
    '{branch: $branch, base_ref: $base_ref, base_sha: $base_sha, worktree_path: $worktree_path, last_pushed_sha: $last_pushed_sha}' \
    > "${gdir}/git-worktree-origin.json"
}

fetch_origin_main_sha() {
  has_origin_remote || fail "Remote 'origin' is required to fetch origin/main."
  git fetch origin '+refs/heads/main:refs/remotes/origin/main' >&2 \
    || fail "Failed to fetch origin/main."
  git rev-parse --verify 'refs/remotes/origin/main^{commit}' 2>/dev/null \
    || fail "Remote ref 'origin/main' not found after fetch."
}

is_linked_worktree() {
  [[ "$(git_dir)" != "$(git_common_dir)" ]]
}

require_linked_worktree() {
  if ! is_linked_worktree; then
    fail "Direct work in the primary worktree is not allowed. Run 'branch.sh <author> <feature-name>' to fetch origin/main and create a new worktree first."
  fi
  local meta current_branch top meta_branch meta_base_sha meta_wt_path
  meta="$(worktree_meta_path)"
  [[ -f "$meta" ]] \
    || fail "Worktree origin metadata not found. Create a new worktree with 'branch.sh <author> <feature-name>' instead of reusing or manually creating a worktree."
  current_branch="$(git_current_branch)"
  top="$(CDPATH= cd -P -- "$(git_top_level)" && pwd -P)"
  meta_branch="$(jq -r '.branch // ""' "$meta")"
  meta_base_sha="$(jq -r '.base_sha // ""' "$meta")"
  meta_wt_path="$(jq -r '.worktree_path // ""' "$meta")"
  [[ "$meta_branch" == "$current_branch" ]] \
    || fail "Current branch '${current_branch}' does not match worktree origin branch '${meta_branch}'. Create a new worktree with 'branch.sh <author> <feature-name>'."
  [[ "$meta_wt_path" == "$top" ]] \
    || fail "Worktree path '${top}' does not match recorded origin path '${meta_wt_path}'. Create a new worktree with 'branch.sh <author> <feature-name>'."
  [[ -n "$meta_base_sha" ]] && git merge-base --is-ancestor "$meta_base_sha" HEAD >/dev/null 2>&1 \
    || fail "Current HEAD is not descended from recorded origin/main base '${meta_base_sha}'. Run 'rebase.sh' or create a new worktree with 'branch.sh'."
}

main_worktree_top_level() {
  local common_dir
  common_dir="$(git_common_dir)"
  if [[ "$(basename "$common_dir")" == ".git" ]]; then
    dirname "$common_dir"
  else
    git_top_level
  fi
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
