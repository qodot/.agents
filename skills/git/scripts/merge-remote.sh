#!/usr/bin/env bash
# Remote server-side merge helper via GitHub Merges API (`POST /repos/{owner}/{repo}/merges`).

merge_via_origin_github() {
  local origin_repo="$1"
  local target_base_branch="$2"
  local branch="$3"
  local head_sha="$4"
  local merge_subject="$5"
  local merge_message="$6"
  local commit_count="$7"
  local keep_branch="$8"

  git push -u origin "$branch" >&2 \
    || fail "Failed to push branch '${branch}' to origin. Check remote branch state and retry."

  local api_out api_err api_rc=0
  api_err="$(mktemp -t git-merge-api-err-XXXXXX)"
  api_out="$(run_gh api "repos/${origin_repo}/merges" -X POST \
    -f base="$target_base_branch" \
    -f head="$head_sha" \
    -f commit_message="$merge_message" 2>"$api_err")" || api_rc=$?

  if (( api_rc != 0 )); then
    local err_text
    err_text="$(cat "$api_err")"
    rm -f "$api_err"
    if grep -Eqi '409|Merge conflict' <<<"$err_text"; then
      fail "Merge conflict merging '${branch}' into 'origin/${target_base_branch}'. Run 'rebase.sh' (or merge origin/${target_base_branch}), re-verify tests and review, then retry merge.sh."
    fi
    fail "GitHub merge API failed for '${branch}' -> '${target_base_branch}': ${err_text}"
  fi
  rm -f "$api_err"

  git fetch origin "$target_base_branch" >&2 || true

  local merge_sha=""
  if [[ -n "${api_out//[[:space:]]/}" ]]; then
    merge_sha="$(jq -r '.sha // ""' <<<"$api_out" 2>/dev/null || true)"
  fi
  if [[ -z "$merge_sha" ]]; then
    merge_sha="$(git rev-parse "origin/${target_base_branch}" 2>/dev/null || git ls-remote origin "refs/heads/${target_base_branch}" 2>/dev/null | awk '{print $1}')"
  fi

  rm -f "$(stamp_path)"

  local deleted_local="false" deleted_remote="false"
  if [[ "$keep_branch" -eq 0 ]]; then
    local remote_branch_sha
    remote_branch_sha="$(git ls-remote origin "refs/heads/${branch}" 2>/dev/null | awk '{print $1}' || true)"
    if [[ "$remote_branch_sha" == "$head_sha" ]] && git push origin --delete "$branch" >&2; then
      deleted_remote="true"
    fi
    if git show-ref --verify --quiet "refs/heads/${target_base_branch}" && git checkout "$target_base_branch" >/dev/null 2>&1; then
      git merge --ff-only "origin/${target_base_branch}" >&2 || true
    else
      git checkout --detach "origin/${target_base_branch}" >&2 || true
    fi
    if git branch -d "$branch" >&2; then
      deleted_local="true"
    fi
  fi

  jq -n \
    --arg base "$target_base_branch" \
    --arg merged_branch "$branch" \
    --arg merge_subject "$merge_subject" \
    --arg merge_sha "$merge_sha" \
    --arg mode "origin_github_api" \
    --argjson commit_count "$commit_count" \
    --argjson pushed true \
    --argjson deleted_local_branch "$deleted_local" \
    --argjson deleted_remote_branch "$deleted_remote" \
    '{
      ok: true,
      mode: $mode,
      base: $base,
      merged_branch: $merged_branch,
      merge_subject: $merge_subject,
      merge_sha: $merge_sha,
      commit_count: $commit_count,
      pushed: $pushed,
      deleted_local_branch: $deleted_local_branch,
      deleted_remote_branch: $deleted_remote_branch
    }'
}
