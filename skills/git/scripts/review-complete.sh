#!/usr/bin/env bash
# Pre-merge review completion helper (`review.sh complete`).

cmd_complete() {
  local review_dir="" note="" review_file="" profile_id="" session_id="" allow_no_session=0 allow_secrets=0 keep_dir=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
      --note) require_arg "$1" $#; note="$2"; shift 2 ;;
      --review-file) require_arg "$1" $#; review_file="$2"; shift 2 ;;
      --profile-id) require_arg "$1" $#; profile_id="$2"; shift 2 ;;
      --session-id) require_arg "$1" $#; session_id="$2"; shift 2 ;;
      --allow-no-session) allow_no_session=1; shift ;;
      --allow-secret-matches) allow_secrets=1; shift ;;
      --keep-dir) keep_dir=1; shift ;;
      *) fail "Unknown option for review.sh complete: $1" ;;
    esac
  done
  [[ -n "$review_dir" && -f "${review_dir}/review-state.json" && -f "${review_dir}/review-input.md" ]] \
    || fail "Invalid review directory (missing review-state.json or review-input.md): ${review_dir}"
  [[ -n "${note//[$'\t\r\n ']/}" ]] || fail "Provide --note summarizing the review verification outcome."
  [[ -n "$session_id" || "$allow_no_session" -eq 1 ]] \
    || fail "Provide --session-id from Pado MCP review (or pass --allow-no-session for explicit fallback)."

  [[ -z "$review_file" ]] && review_file="${review_dir}/pado-review.md"
  [[ -s "$review_file" ]] || fail "Required Pado review output not found or empty: ${review_file}."

  local state_file="${review_dir}/review-state.json"
  local base_ref prepared_head prepared_branch prepared_repo_root review_target secret_scan prepared_ci_status prepared_ci_command
  base_ref="$(jq -r '.base_ref' "$state_file")"
  prepared_head="$(jq -r '.prepared_head_sha' "$state_file")"
  prepared_branch="$(jq -r '.branch // ""' "$state_file")"
  prepared_repo_root="$(jq -r '.repo_root // ""' "$state_file")"
  review_target="$(jq -r '.review_target // ""' "$state_file")"
  secret_scan="$(jq -r '.secret_scan' "$state_file")"
  prepared_ci_status="$(jq -r '.ci_status // ""' "$state_file")"
  prepared_ci_command="$(jq -r '.ci_command // ""' "$state_file")"

  local branch_info head_sha base_sha branch repo_root verified_at sp stamp_json cleaned="false"
  branch_info="$(check_branch_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$branch_info")"
  base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  branch="$(jq -r '.branch' <<<"$branch_info")"
  repo_root="$(git_top_level)"

  if [[ -n "$prepared_repo_root" && "$repo_root" != "$prepared_repo_root" ]]; then
    fail "Review directory belongs to repository '${prepared_repo_root}', not current repository '${repo_root}'."
  fi
  if [[ -n "$prepared_branch" && "$branch" != "$prepared_branch" ]]; then
    fail "Review directory belongs to branch '${prepared_branch}', not current branch '${branch}'."
  fi

  if [[ "$head_sha" != "$prepared_head" ]]; then
    if ! git merge-base --is-ancestor "$prepared_head" "$head_sha" 2>/dev/null; then
      fail "HEAD (${head_sha:0:10}) is not a descendant of prepared review HEAD (${prepared_head:0:10}). Re-run 'review.sh prep' after history rewrite."
    fi
    local rescan_findings
    rescan_findings="$(scan_secrets_range "$base_ref")"
    if [[ -n "$rescan_findings" ]]; then
      if [[ "$allow_secrets" -eq 0 ]]; then
        fail "Secret/sensitive pattern detected in updated HEAD commit history (${rescan_findings})."
      fi
      secret_scan="bypassed_rescan"
    else
      secret_scan="passed_rescan"
    fi
  fi

  local ci_cmd ci_label ci_status="passed"
  sp="$(stamp_path)"
  rm -f "$sp"
  if [[ "$head_sha" == "$prepared_head" && "$prepared_ci_status" == "passed" && -n "$prepared_ci_command" ]]; then
    ci_label="$prepared_ci_command"
  else
    if [[ "${CI_CMD+x}" == "x" && -z "${CI_CMD//[[:space:]]/}" ]]; then
      fail "CI_CMD is set but empty/whitespace. Provide a valid command or unset CI_CMD."
    fi
    ci_cmd="$(resolve_local_ci_command)"
    [[ -n "${ci_cmd//[[:space:]]/}" ]] || fail "No local CI command detected (package.json scripts.ci, mix.exs ci or precommit alias, or Makefile ci target). Set CI_CMD explicitly."
    if [[ -n "${CI_CMD:-}" ]]; then
      ci_label="CI_CMD"
    else
      ci_label="$ci_cmd"
    fi
    run_local_ci "$ci_cmd" "$ci_label"
  fi

  verified_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  stamp_json="$(jq -n \
    --arg head_sha "$head_sha" --arg prepared_head_sha "$prepared_head" \
    --arg base_ref "$base_ref" --arg base_sha "$base_sha" \
    --arg branch "$branch" --arg review_target "$review_target" \
    --arg pado_profile_id "$profile_id" --arg pado_session_id "$session_id" \
    --arg secret_scan "$secret_scan" --arg ci_status "$ci_status" \
    --arg ci_command "$ci_label" --arg note "$note" --arg verified_at "$verified_at" \
    '{head_sha: $head_sha, prepared_head_sha: $prepared_head_sha, base_ref: $base_ref, base_sha: $base_sha, branch: $branch, review_target: $review_target, pado_profile_id: (if $pado_profile_id == "" then null else $pado_profile_id end), pado_session_id: (if $pado_session_id == "" then null else $pado_session_id end), secret_scan: $secret_scan, ci_status: $ci_status, ci_command: $ci_command, note: $note, verified_at: $verified_at}')"
  printf '%s\n' "$stamp_json" > "$sp"

  if [[ "$keep_dir" -eq 0 ]]; then
    rm -rf "$review_dir"
    cleaned="true"
  fi
  jq --arg stamp_file "$sp" --argjson cleaned "$cleaned" \
    '{ok: true, stamp_file: $stamp_file, cleaned_review_dir: $cleaned} + .' <<<"$stamp_json"
}
