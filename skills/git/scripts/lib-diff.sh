#!/usr/bin/env bash
# Diff size and generated-file helpers for `git` skill scripts.

is_generated_file() {
  local path="$1"
  local name="${path##*/}"
  case "$name" in
    bun.lock|bun.lockb|package-lock.json|yarn.lock|pnpm-lock.yaml|Cargo.lock|poetry.lock|uv.lock|Pipfile.lock|composer.lock|Gemfile.lock|go.sum|flake.lock|Podfile.lock|*.min.js|*.min.css|*.pb.go|*.generated.*|*.snap) return 0 ;;
  esac
  local top
  top="$(git_top_level)"
  case "$(git -C "$top" check-attr linguist-generated -- "$path" 2>/dev/null || true)" in
    *': linguist-generated: true' | *': linguist-generated: set') return 0 ;;
    *) return 1 ;;
  esac
}

summarize_numstat_z() {
  local deleted_paths_file="${1:-}"
  local total=0 files_json="[]" excluded_json="[]" excluded_deleted_json="[]"
  local record added deleted path old_path new_path

  is_whole_deleted_file() {
    local target="$1" dpath
    [[ -n "$deleted_paths_file" && -s "$deleted_paths_file" ]] || return 1
    while IFS= read -r -d '' dpath; do
      [[ "$dpath" == "$target" ]] && return 0
    done < "$deleted_paths_file"
    return 1
  }

  while IFS= read -r -d '' record; do
    [[ -z "$record" ]] && continue
    IFS=$'\t' read -r added deleted path <<<"$record"
    if [[ -z "$path" ]]; then
      IFS= read -r -d '' old_path || break
      IFS= read -r -d '' new_path || break
      if is_generated_file "$old_path" && is_generated_file "$new_path"; then
        excluded_json="$(jq -c --arg p "${old_path} => ${new_path}" '. + [$p]' <<<"$excluded_json")"
        continue
      fi
      path="${old_path} => ${new_path}"
    else
      if is_generated_file "$path"; then
        excluded_json="$(jq -c --arg p "$path" '. + [$p]' <<<"$excluded_json")"
        continue
      fi
      if is_whole_deleted_file "$path"; then
        excluded_deleted_json="$(jq -c --arg p "$path" '. + [$p]' <<<"$excluded_deleted_json")"
        continue
      fi
    fi
    if [[ "$added" == "-" || "$deleted" == "-" ]]; then
      files_json="$(jq -c --arg p "$path" '. + [{path: $p, added: 0, deleted: 0, binary: true}]' <<<"$files_json")"
      continue
    fi
    total=$((total + added + deleted))
    files_json="$(jq -c --arg p "$path" --argjson a "$added" --argjson d "$deleted" \
      '. + [{path: $p, added: $a, deleted: $d, binary: false}]' <<<"$files_json")"
  done

  jq -n --argjson total "$total" --argjson limit "$MAX_COMMIT_LINES" \
    --argjson files "$files_json" --argjson excluded "$excluded_json" \
    --argjson excluded_deleted "$excluded_deleted_json" \
    '{total_lines: $total, limit: $limit, files: $files, excluded_generated: $excluded, excluded_deleted: $excluded_deleted}'
}

check_staged_size() {
  local amend="${1:-0}" tmp_stat tmp_deleted base_tree=""
  tmp_stat="$(mktemp -t git-numstat-XXXXXX)"
  tmp_deleted="$(mktemp -t git-deleted-XXXXXX)"
  if [[ "$amend" -eq 1 ]]; then
    if git rev-parse --verify HEAD~1 >/dev/null 2>&1; then
      base_tree="HEAD~1"
    else
      base_tree="$(git hash-object -t tree /dev/null)"
    fi
    git -c core.quotepath=false diff --cached --numstat -M -z "$base_tree" > "$tmp_stat"
    git -c core.quotepath=false diff --cached --diff-filter=D --name-only -M -z "$base_tree" > "$tmp_deleted"
  else
    git -c core.quotepath=false diff --cached --numstat -M -z > "$tmp_stat"
    git -c core.quotepath=false diff --cached --diff-filter=D --name-only -M -z > "$tmp_deleted"
  fi
  if [[ ! -s "$tmp_stat" ]]; then
    rm -f "$tmp_stat" "$tmp_deleted"
    fail "No staged changes found. Stage changes before committing."
  fi
  local summary total breakdown
  summary="$(summarize_numstat_z "$tmp_deleted" < "$tmp_stat")"
  rm -f "$tmp_stat" "$tmp_deleted"
  total="$(jq -r '.total_lines' <<<"$summary")"
  if (( total > MAX_COMMIT_LINES )); then
    breakdown="$(jq -r '.files[] | select((.added + .deleted) > 0) | "  - \(.path): +\(.added) / -\(.deleted)"' <<<"$summary")"
    fail "Staged diff has ${total} non-generated lines (limit: <= ${MAX_COMMIT_LINES}). Split into smaller logical commits.
${breakdown}"
  fi
  printf '%s\n' "$summary"
}
