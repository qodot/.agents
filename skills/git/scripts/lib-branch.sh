#!/usr/bin/env bash
# Branch constraint checks for `git` skill scripts.

check_branch_constraints() {
  local base_ref="$1"
  local branch head_sha log_out
  require_linked_worktree
  branch="$(git_current_branch)"
  validate_branch_name "$branch"
  check_working_tree_clean

  log_out="$(git log --format='%H	%s' "${base_ref}..HEAD")"
  if [[ -z "$log_out" ]]; then
    fail "No commits found in '${base_ref}..HEAD'."
  fi

  local commits_json="[]" oversized_msg="" merge_commits_msg="" count=0
  local sha subject parents summary lines excluded_json
  local tmp_stat tmp_deleted
  tmp_stat="$(mktemp -t git-commit-numstat-XXXXXX)"
  tmp_deleted="$(mktemp -t git-commit-deleted-XXXXXX)"

  while IFS=$'\t' read -r sha subject; do
    [[ -z "$sha" ]] && continue
    count=$((count + 1))
    parents="$(git rev-list --parents -n 1 "$sha" | awk '{print NF - 1}')"
    if (( parents > 1 )); then
      merge_commits_msg="${merge_commits_msg}  - ${sha:0:10} ${subject}"$'\n'
    fi
    git -c core.quotepath=false diff-tree --no-commit-id --numstat -M -z -r --root "$sha" > "$tmp_stat"
    git -c core.quotepath=false diff-tree --no-commit-id --diff-filter=D --name-only -M -z -r --root "$sha" > "$tmp_deleted"
    summary="$(summarize_numstat_z "$tmp_deleted" < "$tmp_stat")"
    lines="$(jq -r '.total_lines' <<<"$summary")"
    excluded_json="$(jq -c '.excluded_generated' <<<"$summary")"
    commits_json="$(jq -c \
      --arg sha "${sha:0:10}" \
      --arg full_sha "$sha" \
      --arg subject "$subject" \
      --argjson lines "$lines" \
      --argjson excluded "$excluded_json" \
      '. + [{sha: $sha, full_sha: $full_sha, subject: $subject, lines: $lines, excluded: $excluded}]' \
      <<<"$commits_json")"
    if (( lines > MAX_COMMIT_LINES )); then
      oversized_msg="${oversized_msg}  - ${sha:0:10} (${lines} lines) ${subject}"$'\n'
    fi
  done <<<"$log_out"
  rm -f "$tmp_stat" "$tmp_deleted"

  if [[ -n "$merge_commits_msg" ]]; then
    fail "Feature branch contains internal merge commit(s). Run rebase.sh onto '${base_ref}' to keep feature commits clean:
${merge_commits_msg}"
  fi

  if (( count > MAX_BRANCH_COMMITS )); then
    local listing
    listing="$(jq -r '.[] | "  - \(.sha) (\(.lines) lines) \(.subject)"' <<<"$commits_json")"
    fail "Branch has ${count} commits (limit: <= ${MAX_BRANCH_COMMITS}). Split into smaller work units.
${listing}"
  fi

  if [[ -n "$oversized_msg" ]]; then
    fail "Commit(s) exceed ${MAX_COMMIT_LINES} non-generated lines:
${oversized_msg}"
  fi

  head_sha="$(git_head_sha)"
  jq -n \
    --arg branch "$branch" \
    --arg base_ref "$base_ref" \
    --arg head_sha "$head_sha" \
    --argjson commit_count "$count" \
    --argjson commits "$commits_json" \
    '{branch: $branch, base_ref: $base_ref, head_sha: $head_sha, commit_count: $commit_count, commits: $commits}'
}
