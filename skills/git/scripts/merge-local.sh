#!/usr/bin/env bash
# Local --no-ff merge fallback for --no-push or non-GitHub remotes.

merge_via_local_noff() {
  local base_ref="$1"
  local target_base_branch="$2"
  local branch="$3"
  local merge_subject="$4"
  local title="$5"
  local body="$6"
  local commit_count="$7"
  local keep_branch="$8"
  local no_push="$9"

  if [[ "$no_push" -eq 0 ]] && has_origin_remote; then
    git fetch origin "$target_base_branch" >&2 || fail "Failed to fetch origin/${target_base_branch}."
    git rev-parse --verify "origin/${target_base_branch}" >/dev/null 2>&1 && base_ref="origin/${target_base_branch}"
  fi
  local expected_base_sha
  expected_base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve ${base_ref}."

  if git show-ref --verify --quiet "refs/heads/${target_base_branch}"; then
    git checkout "$target_base_branch" >&2 || fail "Failed to checkout '${target_base_branch}'."
    if [[ "$(git_head_sha)" != "$expected_base_sha" ]]; then
      if ! git merge --ff-only "$expected_base_sha" >&2; then
        git checkout "$branch" >&2 || true
        fail "Local '${target_base_branch}' diverged from '${base_ref}'. Sync '${target_base_branch}' first."
      fi
    fi
    if [[ "$(git_head_sha)" != "$expected_base_sha" ]]; then
      git checkout "$branch" >&2 || true
      fail "Local '${target_base_branch}' is ahead of '${base_ref}'. Push or reset local '${target_base_branch}' before merging."
    fi
  else
    git checkout -b "$target_base_branch" "$expected_base_sha" >&2 || fail "Failed to create local '${target_base_branch}'."
  fi

  local prev_base_sha merge_sha pushed="false" deleted_local="false" deleted_remote="false"
  prev_base_sha="$(git_head_sha)"

  local merge_args=(merge --no-ff "$branch" -m "$merge_subject")
  [[ -n "${title//[[:space:]]/}" ]] && merge_args+=(-m "$title")
  [[ -n "${body//[[:space:]]/}" ]] && merge_args+=(-m "$body")

  if ! git "${merge_args[@]}" >&2; then
    git merge --abort >/dev/null 2>&1 || true
    git checkout "$branch" >&2 || true
    fail "git merge --no-ff conflicted or failed. Restored branch '${branch}'."
  fi

  merge_sha="$(git_head_sha)"
  if [[ "$no_push" -eq 0 ]] && has_origin_remote; then
    if ! git push origin "$target_base_branch" >&2; then
      git reset --hard "$prev_base_sha" >&2 || true
      git checkout "$branch" >&2 || true
      fail "git push origin ${target_base_branch} failed (remote advanced). Rolled back local '${target_base_branch}' and restored '${branch}'."
    fi
    pushed="true"
  fi

  rm -f "$(stamp_path)"
  if [[ "$keep_branch" -eq 0 ]]; then
    git branch -d "$branch" >&2 && deleted_local="true"
    if [[ "$pushed" == "true" ]] && git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
      git push origin --delete "$branch" >&2 && deleted_remote="true"
    fi
  fi

  jq -n \
    --arg base "$target_base_branch" --arg merged_branch "$branch" \
    --arg merge_subject "$merge_subject" --arg merge_sha "$merge_sha" \
    --arg mode "local_noff" --argjson commit_count "$commit_count" \
    --argjson pushed "$pushed" --argjson deleted_local_branch "$deleted_local" \
    --argjson deleted_remote_branch "$deleted_remote" \
    '{ok: true, mode: $mode, base: $base, merged_branch: $merged_branch, merge_subject: $merge_subject, merge_sha: $merge_sha, commit_count: $commit_count, pushed: $pushed, deleted_local_branch: $deleted_local_branch, deleted_remote_branch: $deleted_remote_branch}'
}
