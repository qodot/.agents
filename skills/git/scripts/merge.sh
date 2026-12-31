#!/usr/bin/env bash
# Merge a reviewed feature branch into origin/<base> via GitHub Merges API (or local --no-ff fallback).

set -euo pipefail
SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"
# shellcheck source=review-complete.sh
source "${SCRIPT_DIR}/review-complete.sh"
# shellcheck source=merge-remote.sh
source "${SCRIPT_DIR}/merge-remote.sh"
# shellcheck source=merge-local.sh
source "${SCRIPT_DIR}/merge-local.sh"

ensure_jq

title="" body="" body_file="" base="" keep_branch=0 no_push=0
review_dir="" review_file="" profile_id="" session_id="" note=""
allow_no_session=0 allow_secrets=0 keep_dir=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: merge.sh [--review-dir <dir> --session-id <id> --note "<summary>" [--profile-id <id>] [--review-file <path>]] [--title "<summary>"] [--body "<text>" | --body-file <path>] [--base <ref>] [--keep-branch] [--no-push]\n'
      exit 0
      ;;
    --title) require_arg "$1" $#; title="$2"; shift 2 ;;
    --body) require_arg "$1" $#; body="$2"; shift 2 ;;
    --body-file) require_arg "$1" $#; body_file="$2"; shift 2 ;;
    --base) require_arg "$1" $#; base="$2"; shift 2 ;;
    --keep-branch) keep_branch=1; shift ;;
    --no-push) no_push=1; shift ;;
    --review-dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
    --review-file) require_arg "$1" $#; review_file="$2"; shift 2 ;;
    --profile-id) require_arg "$1" $#; profile_id="$2"; shift 2 ;;
    --session-id) require_arg "$1" $#; session_id="$2"; shift 2 ;;
    --note) require_arg "$1" $#; note="$2"; shift 2 ;;
    --allow-no-session) allow_no_session=1; shift ;;
    --allow-secret-matches) allow_secrets=1; shift ;;
    --keep-dir) keep_dir=1; shift ;;
    *) fail "Unknown option for merge.sh: $1" ;;
  esac
done

if [[ -n "$body_file" ]]; then
  [[ -f "$body_file" ]] || fail "Body file not found: ${body_file}"
  body="$(cat "$body_file")"
fi

if [[ -n "$review_dir" ]]; then
  complete_args=(--dir "$review_dir" --note "$note")
  [[ -n "$review_file" ]] && complete_args+=(--review-file "$review_file")
  [[ -n "$profile_id" ]] && complete_args+=(--profile-id "$profile_id")
  [[ -n "$session_id" ]] && complete_args+=(--session-id "$session_id")
  (( allow_no_session == 1 )) && complete_args+=(--allow-no-session)
  (( allow_secrets == 1 )) && complete_args+=(--allow-secret-matches)
  (( keep_dir == 1 )) && complete_args+=(--keep-dir)
  cmd_complete "${complete_args[@]}" >/dev/null
fi

base_ref="$(resolve_base_ref "$base")"
target_base_branch="${base_ref#origin/}"
branch_info="$(check_branch_constraints "$base_ref")"
head_sha="$(jq -r '.head_sha' <<<"$branch_info")"
branch="$(jq -r '.branch' <<<"$branch_info")"
commit_count="$(jq -r '.commit_count' <<<"$branch_info")"

verify_review_stamp "$base_ref" "$head_sha" "$branch" >/dev/null

origin_owner="$(resolve_origin_owner)"
origin_repo="$(resolve_origin_repo)"
if [[ -n "$origin_owner" ]]; then
  merge_subject="Merge ${origin_owner}/${branch}"
else
  merge_subject="Merge ${branch}"
fi

merge_message="$merge_subject"
[[ -n "${title//[[:space:]]/}" ]] && merge_message="${merge_message}"$'\n\n'"${title}"
[[ -n "${body//[[:space:]]/}" ]] && merge_message="${merge_message}"$'\n\n'"${body}"

if [[ "$no_push" -eq 0 ]] && has_origin_remote && is_github_origin && [[ -n "$origin_repo" ]]; then
  merge_via_origin_github "$origin_repo" "$target_base_branch" "$branch" "$head_sha" "$merge_subject" "$merge_message" "$commit_count" "$keep_branch"
else
  merge_via_local_noff "$base_ref" "$target_base_branch" "$branch" "$merge_subject" "$title" "$body" "$commit_count" "$keep_branch" "$no_push"
fi
