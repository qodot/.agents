#!/usr/bin/env bash
# Pre-merge review preparation helper (`review.sh prep`).

cmd_prep() {
  local intent="" intent_file="" base="" no_push=0 allow_secrets=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --intent) require_arg "$1" $#; intent="$2"; shift 2 ;;
      --intent-file) require_arg "$1" $#; intent_file="$2"; shift 2 ;;
      --base) require_arg "$1" $#; base="$2"; shift 2 ;;
      --no-push) no_push=1; shift ;;
      --allow-secret-matches) allow_secrets=1; shift ;;
      *) fail "Unknown option for review.sh prep: $1" ;;
    esac
  done

  local base_ref prepared_base_sha branch_info head_sha branch repo_root
  base_ref="$(resolve_base_ref "$base")"
  prepared_base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  branch_info="$(check_branch_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$branch_info")"
  branch="$(jq -r '.branch' <<<"$branch_info")"
  repo_root="$(git_top_level)"

  if [[ -n "$intent_file" ]]; then
    [[ -f "$intent_file" ]] || fail "Intent file not found: ${intent_file}"
    intent="$(cat "$intent_file")"
  fi
  [[ -n "${intent//[$'\t\r\n ']/}" ]] || fail "Provide non-empty --intent or --intent-file."

  local review_dir input_path
  review_dir="$(mktemp -d -t git-review-XXXXXX)"
  input_path="${review_dir}/review-input.md"

  {
    printf '# 머지 사전 리뷰 요청\n\n'
    printf '1. 변경 의도 부합 여부: 사용자의 요청과 요구사항을 빠짐없이 충족하는지, 의도에서 벗어나거나 불필요하게 확장한 부분이 없는지 먼저 판단하세요.\n'
    printf '2. 결함과 품질: 회귀, 잘못된 결과, 오류 처리 누락, 데이터 정합성, 호환성, 실질적인 테스트 누락을 검토하세요.\n'
    printf '각 지적에 중요도, 파일과 줄, 발생 조건, 실제 영향, 최소 수정 방향을 적고, 지적이 없으면 없다고 답하세요.\n\n'
    printf '## 변경 의도\n%s\n\n' "$intent"
    printf '## 커밋 목록\n'
    git log --oneline "${base_ref}..HEAD"
    printf '\n## Diff\n```diff\n'
    git diff "${base_ref}...HEAD"
    printf '\n```\n'
  } > "$input_path"

  local findings range_findings secret_scan="passed"
  findings="$(scan_secrets_file "$input_path")"
  range_findings="$(scan_secrets_range "$base_ref")"
  if [[ -n "$findings" || -n "$range_findings" ]]; then
    if [[ "$allow_secrets" -eq 0 ]]; then
      rm -rf "$review_dir"
      fail "Secret/sensitive pattern detected in review input or commit history (${findings}${findings:+${range_findings:+; }}${range_findings}). Remove or redact sensitive data before review."
    fi
    secret_scan="bypassed"
  fi

  local ci_cmd ci_label ci_status="passed"
  if [[ "${CI_CMD+x}" == "x" && -z "${CI_CMD//[[:space:]]/}" ]]; then
    rm -rf "$review_dir"
    fail "CI_CMD is set but empty/whitespace. Provide a valid command or unset CI_CMD."
  fi
  ci_cmd="$(resolve_local_ci_command)"
  if [[ -z "${ci_cmd//[[:space:]]/}" ]]; then
    rm -rf "$review_dir"
    fail "No local CI command detected (package.json scripts.ci, mix.exs ci or precommit alias, or Makefile ci target). Set CI_CMD explicitly."
  fi
  if [[ -n "${CI_CMD:-}" ]]; then
    ci_label="CI_CMD"
  else
    ci_label="$ci_cmd"
  fi
  local top sp
  top="$(git_top_level)"
  sp="$(stamp_path)"
  rm -f "$sp"
  if ! (cd "$top" && bash -o pipefail -lc "$ci_cmd" >&2); then
    rm -rf "$review_dir"
    fail "Local CI failed (${ci_label}). Fix CI failures before pushing or requesting review."
  fi

  local post_ci_branch post_ci_head
  post_ci_branch="$(git_current_branch)"
  post_ci_head="$(git_head_sha)"
  if [[ "$post_ci_branch" != "$branch" || "$post_ci_head" != "$head_sha" ]]; then
    rm -rf "$review_dir"
    fail "Branch or HEAD changed during local CI (expected ${branch}@${head_sha:0:10}, got ${post_ci_branch}@${post_ci_head:0:10}). Re-run 'review.sh prep'."
  fi
  if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    rm -rf "$review_dir"
    fail "Tracked working tree changed during local CI. Commit or revert changes and re-run 'review.sh prep'."
  fi

  local repo_name remote_branch review_target pushed="false"
  repo_name="$(resolve_repo_name)"
  remote_branch="origin/${branch}"
  review_target="${repo_name}/${remote_branch}"
  if [[ "$no_push" -eq 0 ]] && has_origin_remote; then
    local meta last_pushed_sha lease_arg meta_base_sha meta_wt_path
    meta="$(worktree_meta_path)"
    last_pushed_sha="$(jq -r '.last_pushed_sha // ""' "$meta")"
    meta_base_sha="$(jq -r '.base_sha // ""' "$meta")"
    meta_wt_path="$(jq -r '.worktree_path // ""' "$meta")"
    lease_arg="refs/heads/${branch}:${last_pushed_sha}"
    git push --force-with-lease="$lease_arg" -u origin "${head_sha}:refs/heads/${branch}" >&2 \
      || fail "Failed to push branch '${branch}' to origin for Pado review (remote branch may have been created or updated externally)."
    write_worktree_meta "$(git_dir)" "$branch" "origin/main" "$meta_base_sha" "$meta_wt_path" "$head_sha"
    pushed="true"
  fi

  local created_at state_json
  created_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  state_json="$(jq -n \
    --arg review_dir "$review_dir" --arg review_input "$input_path" \
    --arg repo_root "$repo_root" --arg repo_name "$repo_name" --arg branch "$branch" \
    --arg remote_branch "$remote_branch" --arg review_target "$review_target" \
    --argjson pushed "$pushed" \
    --arg base_ref "$base_ref" --arg prepared_base_sha "$prepared_base_sha" \
    --arg prepared_head_sha "$head_sha" --arg secret_scan "$secret_scan" \
    --arg ci_status "$ci_status" --arg ci_command "$ci_label" \
    --arg created_at "$created_at" \
    '{
      review_dir: $review_dir,
      review_input: $review_input,
      repo_root: $repo_root,
      repo_name: $repo_name,
      branch: $branch,
      remote_branch: $remote_branch,
      review_target: $review_target,
      pushed: $pushed,
      base_ref: $base_ref,
      prepared_base_sha: $prepared_base_sha,
      prepared_head_sha: $prepared_head_sha,
      secret_scan: $secret_scan,
      ci_status: $ci_status,
      ci_command: $ci_command,
      created_at: $created_at
    }')"
  printf '%s\n' "$state_json" > "${review_dir}/review-state.json"
  jq '{ok: true} + .' <<<"$state_json"
}
