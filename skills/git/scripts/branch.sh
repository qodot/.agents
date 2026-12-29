#!/usr/bin/env bash
# Fetch origin/main and create a new linked worktree with branch (<author>/<feature-name>).

set -euo pipefail
SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ensure_jq

author=""
feature=""
worktree_dir=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: branch.sh <author> <feature-name> [--worktree-dir <path>]\n'
      exit 0
      ;;
    --worktree-dir) require_arg "$1" $#; worktree_dir="$2"; shift 2 ;;
    --from-origin) shift ;;
    -*) fail "Unknown option for branch.sh: $1" ;;
    *)
      if [[ -z "$author" ]]; then author="$1"
      elif [[ -z "$feature" ]]; then feature="$1"
      else fail "Unexpected argument: $1"
      fi
      shift
      ;;
  esac
done

[[ -n "$author" && -n "$feature" ]] || fail "Usage: branch.sh <author> <feature-name> [--worktree-dir <path>]"

branch="${author}/${feature}"
validate_branch_name "$branch"
base_sha="$(fetch_origin_main_sha)"
start_point="origin/main"

remote_check_rc=0
git ls-remote --exit-code --heads origin "refs/heads/${branch}" >/dev/null 2>&1 || remote_check_rc=$?
if (( remote_check_rc == 0 )); then
  fail "Remote branch 'origin/${branch}' already exists. Choose a new feature name."
elif (( remote_check_rc != 2 )); then
  fail "Failed to verify remote branch 'origin/${branch}' (ls-remote exit ${remote_check_rc})."
fi

if [[ -z "$worktree_dir" ]]; then
  main_top="$(main_worktree_top_level)"
  worktree_dir="$(dirname "$main_top")/$(basename "$main_top")-${feature}"
fi

lock_dir="$(git_common_dir)/git-skill-branch-${branch//\//__}.lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
  fail "Another branch.sh process is currently creating '${branch}'. Retry after it finishes."
fi
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT

if git show-ref --verify --quiet "refs/heads/${branch}"; then
  fail "Branch '${branch}' already exists. Choose a new feature name or remove the existing branch first."
fi

if [[ -e "$worktree_dir" || -L "$worktree_dir" ]]; then
  fail "Worktree path already exists: ${worktree_dir}. Choose another --worktree-dir or remove it first."
fi

req_parent="$(dirname "$worktree_dir")"
req_wt_path=""
if [[ -d "$req_parent" ]]; then
  req_wt_path="$(CDPATH= cd -P -- "$req_parent" && pwd -P)/$(basename "$worktree_dir")"
fi

if ! git worktree add -b "$branch" "$worktree_dir" "$base_sha" >&2; then
  if [[ -z "$req_wt_path" && -d "$req_parent" ]]; then
    req_wt_path="$(CDPATH= cd -P -- "$req_parent" && pwd -P)/$(basename "$worktree_dir")"
  fi
  wt_registered_path="$(git worktree list --porcelain | awk -v ref="refs/heads/${branch}" '/^worktree /{w=substr($0,10)} /^branch /{if($2==ref){print w; exit}}')"
  if [[ -n "$req_wt_path" && "$wt_registered_path" == "$req_wt_path" ]] \
    && [[ "$(git -C "$wt_registered_path" rev-parse HEAD 2>/dev/null || true)" == "$base_sha" ]]; then
    git worktree remove --force "$wt_registered_path" >/dev/null 2>&1 || true
  fi
  if git show-ref --verify --quiet "refs/heads/${branch}" \
    && [[ "$(git rev-parse "refs/heads/${branch}")" == "$base_sha" ]] \
    && ! git worktree list --porcelain | grep -Fqx "branch refs/heads/${branch}"; then
    git branch -D "$branch" >/dev/null 2>&1 || true
  fi
  fail "Failed to create worktree '${worktree_dir}' for branch '${branch}' from '${start_point}' (${base_sha})."
fi

worktree_path="$(CDPATH= cd -P -- "$worktree_dir" && pwd -P)"
wt_git_dir="$(git -C "$worktree_path" rev-parse --git-dir)"
wt_git_dir="$(CDPATH= cd -P -- "$wt_git_dir" && pwd -P)"
write_worktree_meta "$wt_git_dir" "$branch" "$start_point" "$base_sha" "$worktree_path"

jq -n \
  --arg branch "$branch" \
  --arg start_point "$start_point" \
  --arg base_sha "$base_sha" \
  --arg worktree_path "$worktree_path" \
  '{ok: true, branch: $branch, start_point: $start_point, base_sha: $base_sha, worktree_path: $worktree_path}'
