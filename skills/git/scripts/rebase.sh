#!/usr/bin/env bash
# Rebase the current feature branch onto the latest base branch.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ensure_jq

base=""
no_fetch=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: rebase.sh [--base <ref>] [--no-fetch]\n'
      exit 0
      ;;
    --base) require_arg "$1" $#; base="$2"; shift 2 ;;
    --no-fetch) no_fetch=1; shift ;;
    *) fail "Unknown option for rebase.sh: $1" ;;
  esac
done

branch="$(git_current_branch)"
validate_branch_name "$branch"
check_working_tree_clean

base_ref="$(resolve_base_ref "$base")"
target_branch="${base_ref#origin/}"
target_ref="$base_ref"

if [[ "$no_fetch" -eq 0 ]] && has_origin_remote; then
  git fetch origin "$target_branch" >&2 || fail "Failed to fetch origin/${target_branch}."
  if git rev-parse --verify "origin/${target_branch}" >/dev/null 2>&1; then
    target_ref="origin/${target_branch}"
  fi
fi

before_sha="$(git_head_sha)"
if ! git rebase "$target_ref" >&2; then
  fail "Rebase onto '${target_ref}' encountered conflicts. Resolve conflicts and run 'git rebase --continue', or abort with 'git rebase --abort'."
fi
after_sha="$(git_head_sha)"

jq -n \
  --arg branch "$branch" \
  --arg onto "$target_ref" \
  --arg base_sha "$(git rev-parse "$target_ref")" \
  --arg before_sha "$before_sha" \
  --arg after_sha "$after_sha" \
  '{ok: true, branch: $branch, onto: $onto, base_sha: $base_sha, before_sha: $before_sha, after_sha: $after_sha}'
