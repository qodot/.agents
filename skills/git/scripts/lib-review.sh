#!/usr/bin/env bash
# Secret scanning, GLM review runner, and review stamp verification helpers.

scan_secrets_file() {
  local file="$1" findings=""

  check_pattern() {
    local r="$1" p="$2" flags="${3:-}" out rc=0
    if [[ "$flags" == "i" ]]; then
      out="$(grep -Eni -e "$p" "$file" 2>/dev/null)" || rc=$?
    else
      out="$(grep -En -e "$p" "$file" 2>/dev/null)" || rc=$?
    fi
    (( rc > 1 )) && fail "Secret scan failed for rule '${r}' (exit code ${rc})."
    if (( rc == 0 )) && [[ -n "$out" ]]; then
      local line_nums
      line_nums="$(head -n 5 <<<"$out" | awk -F: 'NR>1{printf ", "} {printf "line %s", $1}')"
      findings="${findings}${r} (${line_nums}); "
    fi
  }

  check_pattern "private_key" '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'
  check_pattern "aws_access_key" '(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)'
  check_pattern "github_token" '(^|[^A-Za-z0-9_])(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}([^A-Za-z0-9_]|$)'
  check_pattern "github_pat" '(^|[^A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}([^A-Za-z0-9_]|$)'
  check_pattern "slack_token" '(^|[^A-Za-z0-9-])xox[baprs]-[0-9A-Za-z-]{10,}'
  check_pattern "slack_app_token" '(^|[^A-Za-z0-9-])xapp-[0-9A-Za-z-]{10,}'
  check_pattern "openai_or_anthropic_key" '(^|[^A-Za-z0-9_-])sk-(proj-|ant-)?[A-Za-z0-9_-]{20,}'
  check_pattern "google_api_key" '(^|[^A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}'
  check_pattern "jwt_token" 'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'
  check_pattern "db_url_with_password" '(postgres(ql)?|mysql|mongodb(\+srv)?|redis)://[^/[:space:]:@]+:[^/[:space:]@]+@'
  check_pattern "generic_secret_assignment" '(api_key|apikey|secret_key|access_token|auth_token|private_key|client_secret|db_password)[[:space:]]*[:=][[:space:]]*["'"'"'][^"'"'"'[:space:]]{12,}["'"'"']' "i"

  printf '%s' "${findings%; }"
}

glm_available() {
  command -v pi >/dev/null 2>&1 || return 1
  local models
  models="$(pi --list-models 2>/dev/null || true)"
  grep -Eq '^zai[[:space:]]+glm-5\.4([[:space:]]|$)' <<<"$models" || return 1
  pi auth check --no-refresh --model zai/glm-5.4 >/dev/null 2>&1 || return 1
  return 0
}

run_glm_for_dir() {
  local review_dir="$1"
  review_dir="$(cd -- "$review_dir" 2>/dev/null && pwd)" || fail "Invalid review directory: $1"
  local input_path="${review_dir}/review-input.md"
  local output_path="${review_dir}/glm-review.md"
  local err_path="${review_dir}/glm-error.log"
  [[ -f "$input_path" ]] || fail "review-input.md not found in ${review_dir}"

  if ! glm_available; then
    printf 'skipped_unavailable\n'
    return 0
  fi

  if (
    cd "$review_dir" && \
    pi --print --no-session --no-tools --no-extensions --no-mcp \
      --no-skills --no-prompt-templates --no-context-files \
      --model zai/glm-5.4 --thinking low < "$input_path" > "$output_path" 2> "$err_path"
  ); then
    rm -f "$err_path"
    printf 'completed\n'
  else
    rm -f "$output_path"
    printf 'failed\n'
  fi
}

verify_review_stamp() {
  local base_ref="$1"
  local head_sha="$2"
  local sp stamp_head stamp_base
  sp="$(stamp_path)"
  [[ -f "$sp" ]] || fail "Pre-merge review stamp not found. Run 'review.sh prep', complete subagent review, and run 'review.sh complete' first."
  stamp_head="$(jq -r '.head_sha // ""' "$sp")"
  stamp_base="$(jq -r '.base_ref // ""' "$sp")"
  if [[ "$stamp_head" != "$head_sha" ]]; then
    fail "Review stamp HEAD (${stamp_head}) does not match current HEAD (${head_sha}). Re-run review verification for the latest commits."
  fi
  if [[ "$stamp_base" != "$base_ref" ]]; then
    fail "Review stamp base_ref (${stamp_base}) does not match requested base (${base_ref})."
  fi
  cat "$sp"
}
