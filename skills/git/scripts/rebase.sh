#!/usr/bin/env bash
# Rebase the current feature branch onto the latest base branch.

set -euo pipefail
SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ensure_jq

no_fetch=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: rebase.sh [--no-fetch]\n'
      exit 0
      ;;
    --no-fetch) no_fetch=1; shift ;;
    *) fail "Unknown option for rebase.sh: $1" ;;
  esac
done

require_linked_worktree
branch="$(git_current_branch)"
validate_branch_name "$branch"
check_working_tree_clean

meta="$(worktree_meta_path)"
old_base_sha="$(jq -r '.base_sha // ""' "$meta")"
last_pushed_sha="$(jq -r '.last_pushed_sha // ""' "$meta")"
target_ref="origin/main"

if [[ "$no_fetch" -eq 0 ]]; then
  new_base_sha="$(fetch_origin_main_sha)"
else
  new_base_sha="$(git rev-parse --verify 'refs/remotes/origin/main^{commit}' 2>/dev/null)" \
    || fail "Remote ref 'origin/main' not found. Re-run rebase.sh without --no-fetch."
fi

[[ -n "$old_base_sha" ]] && git merge-base --is-ancestor "$old_base_sha" "$new_base_sha" >/dev/null 2>&1 \
  || fail "Refusing to rebase onto '${target_ref}' (${new_base_sha:0:10}): not descended from recorded base (${old_base_sha:0:10})."

before_sha="$(git_head_sha)"
if ! git rebase "$new_base_sha" >&2; then
  fail "Rebase onto '${target_ref}' encountered conflicts. Resolve conflicts and run 'git rebase --continue', or abort with 'git rebase --abort'."
fi
after_sha="$(git_head_sha)"
wt_top="$(CDPATH= cd -P -- "$(git_top_level)" && pwd -P)"
write_worktree_meta "$(git_dir)" "$branch" "$target_ref" "$new_base_sha" "$wt_top" "$last_pushed_sha"

jq -n \
  --arg branch "$branch" \
  --arg onto "$target_ref" \
  --arg base_sha "$new_base_sha" \
  --arg before_sha "$before_sha" \
  --arg after_sha "$after_sha" \
  '{ok: true, branch: $branch, onto: $onto, base_sha: $base_sha, before_sha: $before_sha, after_sha: $after_sha}'
