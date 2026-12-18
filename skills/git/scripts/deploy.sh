#!/usr/bin/env bash
# Extract merge-commit release notes, verify CI on base, and run tag/release/deploy steps.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"
# shellcheck source=deploy-notes.sh
source "${SCRIPT_DIR}/deploy-notes.sh"
# shellcheck source=deploy-checks.sh
source "${SCRIPT_DIR}/deploy-checks.sh"

ensure_jq

base="" tag="" notes_only=0 from_ref="" to_ref="HEAD"
markdown_out=0 skip_ci=0 skip_fetch=0 execute=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      cat <<'EOF'
Usage:
  deploy.sh --notes-only [--from <ref>] [--to <ref>] [--markdown]
  deploy.sh [--base <ref>] [--tag <vX.Y.Z>] [--skip-ci-check] [--skip-fetch] [--execute]
EOF
      exit 0
      ;;
    --notes-only) notes_only=1; shift ;;
    --from) require_arg "$1" $#; from_ref="$2"; shift 2 ;;
    --to) require_arg "$1" $#; to_ref="$2"; shift 2 ;;
    --markdown) markdown_out=1; shift ;;
    --base) require_arg "$1" $#; base="$2"; shift 2 ;;
    --tag) require_arg "$1" $#; tag="$2"; shift 2 ;;
    --skip-ci-check) skip_ci=1; shift ;;
    --skip-fetch) skip_fetch=1; shift ;;
    --execute) execute=1; shift ;;
    *) fail "Unknown option for deploy.sh: $1" ;;
  esac
done

if [[ "$notes_only" -eq 1 ]]; then
  if [[ "$markdown_out" -eq 1 ]]; then
    extract_release_notes "$from_ref" "$to_ref" "markdown"
  else
    extract_release_notes "$from_ref" "$to_ref" "json"
  fi
  exit 0
fi

check_working_tree_clean
current_branch="$(git_current_branch)"
base_ref="$(resolve_base_ref "$base")"
target_base_branch="${base_ref#origin/}"
[[ "$current_branch" == "$target_base_branch" ]] \
  || fail "deploy.sh must run on '${target_base_branch}' (current branch: '${current_branch}')."

head_sha="$(git_head_sha)"
if [[ "$skip_fetch" -eq 0 ]] && has_origin_remote; then
  git fetch origin "$target_base_branch" >&2 || fail "Failed to fetch origin/${target_base_branch}."
  remote_sha="$(git rev-parse "origin/${target_base_branch}" 2>/dev/null)" || fail "Failed to resolve origin/${target_base_branch}."
  [[ "$head_sha" == "$remote_sha" ]] \
    || fail "Local '${target_base_branch}' (${head_sha:0:10}) does not match origin/${target_base_branch} (${remote_sha:0:10}). Pull or push first."
fi

ci_status="skipped" ci_runs="[]"
if [[ "$skip_ci" -eq 0 ]] && has_origin_remote && command -v "$GH_BIN" >/dev/null 2>&1; then
  ci_res="$(check_ci_for_commit "$target_base_branch" "$head_sha")"
  ci_status="$(jq -r '.status' <<<"$ci_res")"
  ci_runs="$(jq -c '.runs' <<<"$ci_res")"
fi

deploy_res="$(detect_and_run_deploy "$execute")"
strategy="$(jq -r '.strategy' <<<"$deploy_res")"
deploy_detail="$(jq -r '.detail' <<<"$deploy_res")"
release_url=""
[[ -n "$tag" ]] && release_url="$(create_tag_and_release "$tag")"

jq -n \
  --arg base "$target_base_branch" --arg head_sha "$head_sha" \
  --arg ci_status "$ci_status" --argjson ci_runs "$ci_runs" \
  --arg strategy "$strategy" --arg deploy_detail "$deploy_detail" \
  --arg tag "$tag" --arg release_url "$release_url" \
  '{ok: true, base: $base, head_sha: $head_sha, ci_status: $ci_status, ci_runs: $ci_runs, strategy: $strategy, deploy_detail: (if $deploy_detail == "" then null else $deploy_detail end), tag: (if $tag == "" then null else $tag end), release_url: (if $release_url == "" then null else $release_url end)}'
