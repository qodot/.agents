#!/usr/bin/env bash
# Commit staged changes with protected-branch and size (<100 non-generated lines) guards.

set -euo pipefail
SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ensure_jq

amend=0
message=""
check_staged=0
check_branch=0
base=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: commit.sh -m "<msg>" | --amend [-m "<msg>"] | --check-staged [--amend] | --check-branch [--base <ref>]\n'
      exit 0
      ;;
    -m|--message) require_arg "$1" $#; message="$2"; shift 2 ;;
    --amend) amend=1; shift ;;
    --check-staged) check_staged=1; shift ;;
    --check-branch) check_branch=1; shift ;;
    --base) require_arg "$1" $#; base="$2"; shift 2 ;;
    *) fail "Unknown option for commit.sh: $1" ;;
  esac
done

if [[ "$check_branch" -eq 1 ]]; then
  base_ref="$(resolve_base_ref "$base")"
  info="$(check_branch_constraints "$base_ref")"
  jq '{ok: true} + .' <<<"$info"
  exit 0
fi

require_linked_worktree
branch="$(git_current_branch)"
validate_branch_name "$branch"
summary="$(check_staged_size "$amend")"

if [[ "$check_staged" -eq 1 ]]; then
  jq --arg branch "$branch" '{ok: true, branch: $branch} + .' <<<"$summary"
  exit 0
fi

commit_args=(commit)
if [[ "$amend" -eq 1 ]]; then
  commit_args+=(--amend)
fi
if [[ -n "$message" ]]; then
  commit_args+=(-m "$message")
elif [[ "$amend" -eq 1 ]]; then
  commit_args+=(--no-edit)
else
  fail "Provide -m <message> (or --amend to reuse the message)."
fi

git "${commit_args[@]}" >&2 || fail "git commit failed."
head_sha="$(git_head_sha)"
jq --arg branch "$branch" --arg head_sha "$head_sha" '{ok: true, branch: $branch, head_sha: $head_sha} + .' <<<"$summary"
