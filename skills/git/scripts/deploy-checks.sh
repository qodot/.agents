#!/usr/bin/env bash
# CI check, deploy strategy, and tag/release helpers for `deploy.sh`.

check_ci_for_commit() {
  local target_base_branch="$1" head_sha="$2"
  local ci_runs run_count failed_count pending_count
  if ! ci_runs="$(run_gh run list --branch "$target_base_branch" --commit "$head_sha" --json name,status,conclusion,url)"; then
    fail "Failed to query CI status on ${target_base_branch} (${head_sha:0:10}). Check gh auth/network or pass --skip-ci-check."
  fi
  run_count="$(jq 'length' <<<"$ci_runs")"
  if (( run_count == 0 )); then
    fail "No CI runs found on ${target_base_branch} (${head_sha:0:10}). Wait for CI or pass --skip-ci-check."
  fi
  failed_count="$(jq '[.[] | select(.status == "completed" and (.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral"))] | length' <<<"$ci_runs")"
  pending_count="$(jq '[.[] | select(.status != "completed")] | length' <<<"$ci_runs")"
  if (( failed_count > 0 )); then
    fail "CI failed on ${target_base_branch} (${head_sha:0:10}). Fix CI before deploying."
  elif (( pending_count > 0 )); then
    fail "CI is still running on ${target_base_branch} (${head_sha:0:10}). Wait for CI completion or pass --skip-ci-check."
  fi
  jq -n --arg status "passed" --argjson runs "$ci_runs" '{status: $status, runs: $runs}'
}

detect_and_run_deploy() {
  local execute="$1" top strategy="git_push" detail=""
  top="$(git_top_level)"
  if [[ -x "${top}/.github/scripts/deploy.sh" ]]; then
    strategy="repo_deploy_script"
    detail="${top}/.github/scripts/deploy.sh"
    if [[ "$execute" -eq 1 ]]; then
      "${top}/.github/scripts/deploy.sh" >&2 || fail "Repository deploy script failed."
    fi
  elif [[ -f "${top}/.vercel/project.json" ]]; then
    strategy="vercel_auto"
    detail="$(jq -r '.projectName // "vercel"' "${top}/.vercel/project.json" 2>/dev/null || printf 'vercel')"
  fi
  jq -n --arg strategy "$strategy" --arg detail "$detail" '{strategy: $strategy, detail: $detail}'
}

create_tag_and_release() {
  local tag="$1" release_url="" notes_md
  git rev-parse --verify "refs/tags/${tag}" >/dev/null 2>&1 && fail "Tag '${tag}' already exists."
  notes_md="$(extract_release_notes "" "HEAD" "markdown")"
  [[ -n "$notes_md" ]] || notes_md="- Release ${tag}"
  git tag -a "$tag" -m "Release ${tag}" >&2 || fail "Failed to create tag ${tag}."
  if has_origin_remote; then
    git push origin "$tag" >&2 || fail "Failed to push tag ${tag}."
    if command -v "$GH_BIN" >/dev/null 2>&1; then
      release_url="$(run_gh release create "$tag" --title "$tag" --notes "$notes_md" 2>/dev/null | tail -n 1 || true)"
    fi
  fi
  printf '%s\n' "$release_url"
}
