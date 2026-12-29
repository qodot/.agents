#!/usr/bin/env bash
# Local --no-ff merge fallback for --no-push or non-GitHub remotes.

check_no_untracked_overwrite() {
  local dir="$1" target_ref="$2"
  local conflicts="" p cur
  while IFS= read -r -d '' p; do
    [[ -n "$p" ]] || continue
    cur="$p"
    while [[ -n "$cur" ]]; do
      if [[ -e "${dir}/${cur}" || -L "${dir}/${cur}" ]] && ! git -C "$dir" --literal-pathspecs ls-files --error-unmatch -- "$cur" >/dev/null 2>&1; then
        if [[ "$cur" == "$p" || -L "${dir}/${cur}" || ! -d "${dir}/${cur}" ]]; then
          conflicts="${conflicts}${conflicts:+$'\n'}${cur}"
          break
        fi
      fi
      [[ "$cur" == */* ]] || break
      cur="${cur%/*}"
    done
  done < <(git -C "$dir" diff --name-only -z --diff-filter=AR HEAD "$target_ref")
  if [[ -n "$conflicts" ]]; then
    fail "Refusing to merge into '${dir}': would overwrite untracked/ignored file(s): ${conflicts}"
  fi
}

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
  local expected_base_sha base_wt=""
  expected_base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve ${base_ref}."
  base_wt="$(git worktree list --porcelain | awk -v ref="refs/heads/${target_base_branch}" '/^worktree /{w=substr($0,10)} /^branch /{if($2==ref){print w; exit}}')"

  local merge_dir="."
  if [[ -n "$base_wt" ]]; then
    merge_dir="$base_wt"
    [[ -z "$(git -C "$merge_dir" status --porcelain --untracked-files=no)" ]] \
      || fail "Worktree '${merge_dir}' holding '${target_base_branch}' has uncommitted changes."
    if [[ "$(git -C "$merge_dir" rev-parse HEAD)" != "$expected_base_sha" ]]; then
      check_no_untracked_overwrite "$merge_dir" "$expected_base_sha"
      git -C "$merge_dir" merge --ff-only "$expected_base_sha" >&2 \
        || fail "Local '${target_base_branch}' in '${merge_dir}' diverged from '${base_ref}'. Sync '${target_base_branch}' first."
    fi
    if [[ "$(git -C "$merge_dir" rev-parse HEAD)" != "$expected_base_sha" ]]; then
      fail "Local '${target_base_branch}' in '${merge_dir}' is ahead of '${base_ref}'. Push or reset local '${target_base_branch}' before merging."
    fi
  elif git show-ref --verify --quiet "refs/heads/${target_base_branch}"; then
    check_no_untracked_overwrite "." "$target_base_branch"
    git checkout "$target_base_branch" >&2 || fail "Failed to checkout '${target_base_branch}'."
    if [[ "$(git_head_sha)" != "$expected_base_sha" ]]; then
      check_no_untracked_overwrite "." "$expected_base_sha"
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
    check_no_untracked_overwrite "." "$expected_base_sha"
    git checkout -b "$target_base_branch" "$expected_base_sha" >&2 || fail "Failed to create local '${target_base_branch}'."
  fi

  local prev_base_sha merge_sha pushed="false" deleted_local="false" deleted_remote="false"
  prev_base_sha="$(git -C "$merge_dir" rev-parse HEAD)"

  check_no_untracked_overwrite "$merge_dir" "$branch"
  local merge_args=(merge --no-ff "$branch" -m "$merge_subject")
  [[ -n "${title//[[:space:]]/}" ]] && merge_args+=(-m "$title")
  [[ -n "${body//[[:space:]]/}" ]] && merge_args+=(-m "$body")

  if ! git -C "$merge_dir" "${merge_args[@]}" >&2; then
    git -C "$merge_dir" merge --abort >/dev/null 2>&1 || true
    [[ -z "$base_wt" ]] && git checkout "$branch" >&2 || true
    fail "git merge --no-ff conflicted or failed. Restored branch '${branch}'."
  fi

  merge_sha="$(git -C "$merge_dir" rev-parse HEAD)"
  if [[ "$no_push" -eq 0 ]] && has_origin_remote; then
    if ! git -C "$merge_dir" push origin "$target_base_branch" >&2; then
      git -C "$merge_dir" reset --hard "$prev_base_sha" >&2 || true
      [[ -z "$base_wt" ]] && git checkout "$branch" >&2 || true
      fail "git push origin ${target_base_branch} failed (remote advanced). Rolled back local '${target_base_branch}' and restored '${branch}'."
    fi
    pushed="true"
  fi

  local meta_file last_pushed_sha=""
  meta_file="$(worktree_meta_path)"
  if [[ -f "$meta_file" ]]; then
    last_pushed_sha="$(jq -r '.last_pushed_sha // ""' "$meta_file")"
  fi
  rm -f "$(stamp_path)" "$meta_file"
  if [[ "$keep_branch" -eq 0 ]]; then
    if [[ -n "$base_wt" ]]; then
      git checkout --detach HEAD >/dev/null 2>&1 || true
    fi
    git branch -d "$branch" >&2 && deleted_local="true"
    if [[ "$pushed" == "true" && -n "$last_pushed_sha" ]]; then
      if git push --force-with-lease="refs/heads/${branch}:${last_pushed_sha}" origin ":refs/heads/${branch}" >&2; then
        deleted_remote="true"
      fi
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
