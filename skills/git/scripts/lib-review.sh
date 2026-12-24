#!/usr/bin/env bash
# Secret scanning and review stamp verification helpers.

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

scan_secrets_range() {
  local base_ref="$1" range_file findings
  range_file="$(mktemp -t git-secret-range-XXXXXX)"
  if ! git log -p --format=fuller "${base_ref}..HEAD" > "$range_file"; then
    rm -f "$range_file"
    fail "Failed to inspect commit range '${base_ref}..HEAD' for secret scan."
  fi
  findings="$(scan_secrets_file "$range_file")"
  rm -f "$range_file"
  printf '%s' "$findings"
}

resolve_local_ci_command() {
  if [[ -n "${CI_CMD:-}" && -n "${CI_CMD//[[:space:]]/}" ]]; then
    printf '%s' "$CI_CMD"
    return 0
  fi
  local top
  top="$(git_top_level)"
  if [[ -f "${top}/package.json" ]] && jq -e '.scripts.ci | type == "string" and length > 0' "${top}/package.json" >/dev/null 2>&1; then
    if [[ -f "${top}/bun.lock" || -f "${top}/bun.lockb" ]] || command -v bun >/dev/null 2>&1; then
      printf 'bun run ci'
    else
      printf 'npm run ci'
    fi
    return 0
  fi
  if [[ -f "${top}/mix.exs" ]]; then
    local aliases_block
    aliases_block="$(awk '
      {
        line = $0
        sub(/#.*/, "", line)
        if (!mode) {
          if (line ~ /^[[:space:]]*defp?[[:space:]]+aliases([[:space:],(]|$)/) {
            if (line ~ /,?[[:space:]]*do:[[:space:]]*\[/) mode = "kw"
            else mode = "fn"
          } else if (match(line, /(^|[[,[:space:]])aliases[[:space:]]*:[[:space:]]*\[/)) {
            mode = "kw"
            line = substr(line, RSTART)
          }
        }
        if (mode) {
          print line
          if (mode == "kw") {
            for (i = 1; i <= length(line); i++) {
              c = substr(line, i, 1)
              if (c == "[") { depth++; saw_bracket = 1 }
              else if (c == "]") { depth-- }
            }
            if (saw_bracket && depth <= 0) exit
          } else if (line ~ /^[[:space:]]*end[[:space:]]*$/) {
            exit
          }
        }
      }
    ' "${top}/mix.exs")"
    if grep -Eq '^[[:space:]]*([^#]*[[,[:space:]])?ci[[:space:]]*:' <<<"$aliases_block"; then
      printf 'mix ci'
      return 0
    fi
    if grep -Eq '^[[:space:]]*([^#]*[[,[:space:]])?precommit[[:space:]]*:' <<<"$aliases_block"; then
      printf 'mix precommit'
      return 0
    fi
  fi
  if [[ -f "${top}/Makefile" ]] && grep -Eq '^ci[[:space:]]*:' "${top}/Makefile"; then
    printf 'make ci'
    return 0
  fi
  printf ''
}

run_local_ci() {
  local cmd="$1" label="${2:-local CI}" top
  top="$(git_top_level)"
  (cd "$top" && bash -o pipefail -lc "$cmd" >&2) \
    || fail "Local CI failed (${label}). Fix CI failures before completing review."
}

verify_review_stamp() {
  local base_ref="$1"
  local head_sha="$2"
  local branch="${3:-}"
  local sp stamp_head stamp_base stamp_branch stamp_ci
  sp="$(stamp_path)"
  [[ -f "$sp" ]] || fail "Pre-merge review stamp not found. Run 'review.sh prep', complete Pado MCP review, and run 'review.sh complete' first."
  stamp_head="$(jq -r '.head_sha // ""' "$sp")"
  stamp_base="$(jq -r '.base_ref // ""' "$sp")"
  stamp_branch="$(jq -r '.branch // ""' "$sp")"
  stamp_ci="$(jq -r '.ci_status // ""' "$sp")"
  if [[ "$stamp_head" != "$head_sha" ]]; then
    fail "Review stamp HEAD (${stamp_head}) does not match current HEAD (${head_sha}). Re-run review verification for the latest commits."
  fi
  if [[ "$stamp_base" != "$base_ref" ]]; then
    fail "Review stamp base_ref (${stamp_base}) does not match requested base (${base_ref})."
  fi
  if [[ -n "$branch" && "$stamp_branch" != "$branch" ]]; then
    fail "Review stamp branch (${stamp_branch}) does not match current branch (${branch})."
  fi
  if [[ "$stamp_ci" != "passed" ]]; then
    fail "Review stamp CI status is '${stamp_ci:-missing}' (expected 'passed'). Re-run 'review.sh complete' so local CI passes."
  fi
  cat "$sp"
}
