#!/usr/bin/env bash
# Merge-commit release notes extraction helper for `deploy.sh`.

extract_release_notes() {
  local from_ref="${1:-}" to_ref="${2:-HEAD}" format="${3:-json}"
  if [[ -z "$from_ref" ]]; then
    from_ref="$(git describe --tags --abbrev=0 "${to_ref}^" 2>/dev/null || git describe --tags --abbrev=0 "$to_ref" 2>/dev/null || true)"
  fi

  local range="$to_ref"
  [[ -n "$from_ref" ]] && range="${from_ref}..${to_ref}"

  local log_cmd=(git log --merges --first-parent --format='%H	%s	%an	%cs')
  if [[ -n "$from_ref" ]]; then
    log_cmd+=("$range")
  else
    log_cmd+=(-n 20 "$to_ref")
  fi

  local raw
  raw="$("${log_cmd[@]}")"
  if [[ -z "$raw" ]]; then
    local fb_cmd=(git log --first-parent --format='%H	%s	%an	%cs')
    if [[ -n "$from_ref" ]]; then
      fb_cmd+=("$range")
    else
      fb_cmd+=(-n 20 "$to_ref")
    fi
    raw="$("${fb_cmd[@]}")"
  fi

  local entries_json="[]" markdown="" sha subject author date_str
  while IFS=$'\t' read -r sha subject author date_str; do
    [[ -z "$sha" ]] && continue
    entries_json="$(jq -c \
      --arg sha "${sha:0:10}" --arg subject "$subject" \
      --arg author "$author" --arg date "$date_str" \
      '. + [{sha: $sha, subject: $subject, author: $author, date: $date}]' \
      <<<"$entries_json")"
    markdown="${markdown}- ${subject} (${sha:0:7}, ${author})"$'\n'
  done <<<"$raw"

  if [[ "$format" == "markdown" ]]; then
    printf '%s' "$markdown"
    return 0
  fi

  jq -n \
    --arg from "${from_ref:-<initial>}" --arg to "$to_ref" \
    --argjson count "$(jq 'length' <<<"$entries_json")" \
    --argjson entries "$entries_json" --arg markdown "$markdown" \
    '{ok: true, from: $from, to: $to, count: $count, entries: $entries, markdown: $markdown}'
}
