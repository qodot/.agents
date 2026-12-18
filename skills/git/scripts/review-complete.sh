#!/usr/bin/env bash
# Pre-merge GLM review and completion helpers (`review.sh glm|complete`).

cmd_glm() {
  local review_dir=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
      *) fail "Unknown option for review.sh glm: $1" ;;
    esac
  done
  [[ -n "$review_dir" && -f "${review_dir}/review-state.json" ]] || fail "Invalid review directory (missing review-state.json): ${review_dir}"

  local glm_status glm_review="" updated
  glm_status="$(run_glm_for_dir "$review_dir")"
  [[ "$glm_status" == "completed" ]] && glm_review="${review_dir}/glm-review.md"

  updated="$(jq --arg glm_status "$glm_status" --arg glm_review "$glm_review" \
    '.glm_status = $glm_status | .glm_review = (if $glm_review == "" then null else $glm_review end)' \
    "${review_dir}/review-state.json")"
  printf '%s\n' "$updated" > "${review_dir}/review-state.json"

  jq -n --arg review_dir "$review_dir" --arg glm_status "$glm_status" --arg glm_review "$glm_review" \
    '{ok: true, review_dir: $review_dir, glm_status: $glm_status, glm_review: (if $glm_review == "" then null else $glm_review end)}'
}

cmd_complete() {
  local review_dir="" note="" subagent_file="" keep_dir=0 allow_glm_failure=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
      --note) require_arg "$1" $#; note="$2"; shift 2 ;;
      --subagent-review-file) require_arg "$1" $#; subagent_file="$2"; shift 2 ;;
      --keep-dir) keep_dir=1; shift ;;
      --allow-glm-failure) allow_glm_failure=1; shift ;;
      *) fail "Unknown option for review.sh complete: $1" ;;
    esac
  done
  [[ -n "$review_dir" && -f "${review_dir}/review-state.json" && -f "${review_dir}/review-input.md" ]] \
    || fail "Invalid review directory (missing review-state.json or review-input.md): ${review_dir}"
  [[ -n "${note//[$'\t\r\n ']/}" ]] || fail "Provide --note summarizing the review verification outcome."

  [[ -z "$subagent_file" ]] && subagent_file="${review_dir}/subagent-review.md"
  [[ -s "$subagent_file" ]] || fail "Required subagent review output not found or empty: ${subagent_file}."

  local state_file="${review_dir}/review-state.json"
  local base_ref prepared_head glm_status secret_scan
  base_ref="$(jq -r '.base_ref' "$state_file")"
  prepared_head="$(jq -r '.prepared_head_sha' "$state_file")"
  glm_status="$(jq -r '.glm_status' "$state_file")"
  secret_scan="$(jq -r '.secret_scan' "$state_file")"

  if [[ "$glm_status" == "failed" && "$allow_glm_failure" -eq 0 ]]; then
    fail "GLM 5.4 review failed (see ${review_dir}/glm-error.log). Re-run 'review.sh glm' or pass --allow-glm-failure."
  fi

  local branch_info head_sha base_sha branch verified_at sp stamp_json cleaned="false"
  branch_info="$(check_branch_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$branch_info")"
  base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  branch="$(jq -r '.branch' <<<"$branch_info")"

  if [[ "$head_sha" != "$prepared_head" ]]; then
    local rescan_file rescan_findings
    rescan_file="$(mktemp -t git-rescan-XXXXXX)"
    { git log --oneline "${base_ref}..HEAD"; git diff "${base_ref}...HEAD"; } > "$rescan_file"
    rescan_findings="$(scan_secrets_file "$rescan_file")"
    rm -f "$rescan_file"
    [[ -z "$rescan_findings" ]] || fail "Secret/sensitive pattern detected in updated HEAD diff (${rescan_findings})."
    secret_scan="passed_rescan"
  fi

  verified_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  sp="$(stamp_path)"
  stamp_json="$(jq -n \
    --arg head_sha "$head_sha" --arg prepared_head_sha "$prepared_head" \
    --arg base_ref "$base_ref" --arg base_sha "$base_sha" \
    --arg branch "$branch" --arg glm_status "$glm_status" \
    --arg secret_scan "$secret_scan" --arg note "$note" --arg verified_at "$verified_at" \
    '{head_sha: $head_sha, prepared_head_sha: $prepared_head_sha, base_ref: $base_ref, base_sha: $base_sha, branch: $branch, glm_status: $glm_status, secret_scan: $secret_scan, note: $note, verified_at: $verified_at}')"
  printf '%s\n' "$stamp_json" > "$sp"

  if [[ "$keep_dir" -eq 0 ]]; then
    rm -rf "$review_dir"
    cleaned="true"
  fi
  jq --arg stamp_file "$sp" --argjson cleaned "$cleaned" \
    '{ok: true, stamp_file: $stamp_file, cleaned_review_dir: $cleaned} + .' <<<"$stamp_json"
}
