#!/usr/bin/env bash
# PR workflow enforcement CLI for the global `pr` skill.
# Compatible with Bash 3.2+ (macOS default bash) and Linux bash.

set -euo pipefail

MAX_COMMIT_LINES=99
MAX_PR_COMMITS=4
GH_BIN="${GH_BIN:-gh}"
STAMP_FILENAME="pr-review-stamp.json"

fail() {
  local msg="$1"
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg error "$msg" '{ok: false, error: $error}' >&2
  else
    printf '{"ok": false, "error": "%s"}\n' "${msg//\"/\\\"}" >&2
  fi
  exit 1
}

require_arg() {
  local opt="$1"
  local argc="$2"
  (( argc >= 2 )) || fail "Option ${opt} requires a value."
}

ensure_jq() {
  if command -v jq >/dev/null 2>&1; then
    return 0
  fi

  printf '[pr.sh] jq not found; attempting automatic installation...\n' >&2

  if command -v brew >/dev/null 2>&1; then
    brew install jq >&2 || fail "Failed to install jq via Homebrew. Install jq manually and retry."
  elif command -v apt-get >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      (apt-get update -qq && apt-get install -y -qq jq) >&2 || fail "Failed to install jq via apt-get."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      (sudo -n apt-get update -qq && sudo -n apt-get install -y -qq jq) >&2 || fail "Failed to install jq via sudo apt-get."
    else
      fail "jq is required and passwordless sudo is unavailable. Run: sudo apt-get install -y jq"
    fi
  elif command -v dnf >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      dnf install -y -q jq >&2 || fail "Failed to install jq via dnf."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo -n dnf install -y -q jq >&2 || fail "Failed to install jq via sudo dnf."
    else
      fail "jq is required and passwordless sudo is unavailable. Run: sudo dnf install -y jq"
    fi
  elif command -v apk >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      apk add --no-cache jq >&2 || fail "Failed to install jq via apk."
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo -n apk add --no-cache jq >&2 || fail "Failed to install jq via sudo apk."
    else
      fail "jq is required and passwordless sudo is unavailable. Run: sudo apk add jq"
    fi
  else
    fail "jq is required but no supported package manager (brew, apt-get, dnf, apk) was found. Install jq manually."
  fi

  command -v jq >/dev/null 2>&1 || fail "jq installation finished but jq is still not on PATH."
}

git_dir() {
  local dir
  dir="$(git rev-parse --git-dir 2>/dev/null)" || fail "Not inside a git repository."
  (cd "$dir" && pwd)
}

git_head_sha() {
  git rev-parse HEAD 2>/dev/null || fail "Failed to resolve HEAD commit."
}

git_current_branch() {
  local branch
  branch="$(git symbolic-ref --short HEAD 2>/dev/null)" || fail "Detached HEAD is not allowed. Checkout a named branch (<author>/<feature-name>)."
  printf '%s\n' "$branch"
}

validate_branch_name() {
  local branch="$1"
  case "$branch" in
    main|master|develop|dev|release|production)
      fail "Protected branch '${branch}' is not allowed. Create a '<author>/<feature-name>' branch."
      ;;
  esac
  if [[ ! "$branch" =~ ^[a-z0-9][a-z0-9-]*/[a-z0-9][a-z0-9-]*$ ]]; then
    fail "Invalid branch name '${branch}'. Expected '<author>/<feature-name>' with lowercase letters, digits, and hyphens."
  fi
}

resolve_base_ref() {
  local explicit="${1:-}"
  if [[ -n "$explicit" ]]; then
    git rev-parse --verify "$explicit" >/dev/null 2>&1 || fail "Base ref not found: ${explicit}"
    printf '%s\n' "$explicit"
    return 0
  fi
  if [[ -n "${BASE_REF:-}" ]] && git rev-parse --verify "$BASE_REF" >/dev/null 2>&1; then
    printf '%s\n' "$BASE_REF"
    return 0
  fi
  local candidate
  for candidate in origin/main origin/master main master; do
    if git rev-parse --verify "$candidate" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  fail "Could not resolve base ref (tried origin/main, origin/master, main, master). Pass --base."
}

is_generated_file() {
  local path="$1"
  local name="${path##*/}"
  case "$name" in
    bun.lock|bun.lockb|package-lock.json|yarn.lock|pnpm-lock.yaml|Cargo.lock|poetry.lock|uv.lock|Pipfile.lock|composer.lock|Gemfile.lock|go.sum|flake.lock|Podfile.lock|*.min.js|*.min.css|*.pb.go|*.generated.*|*.snap)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Reads `git ... --numstat -M -z` from stdin and emits JSON: {total_lines, files, excluded_generated, excluded_deleted}
# Optional $1: file containing NUL-separated paths of whole-file deletions (--diff-filter=D --name-only -z).
summarize_numstat_z() {
  local deleted_paths_file="${1:-}"
  local total=0
  local files_json="[]"
  local excluded_json="[]"
  local excluded_deleted_json="[]"
  local record added deleted path old_path new_path

  is_whole_deleted_file() {
    local target="$1"
    [[ -n "$deleted_paths_file" && -s "$deleted_paths_file" ]] || return 1
    local dpath
    while IFS= read -r -d '' dpath; do
      if [[ "$dpath" == "$target" ]]; then
        return 0
      fi
    done < "$deleted_paths_file"
    return 1
  }

  while IFS= read -r -d '' record; do
    [[ -z "$record" ]] && continue
    IFS=$'\t' read -r added deleted path <<<"$record"
    if [[ -z "$path" ]]; then
      # Rename record in -z format: "<added>\t<deleted>\t\0<old_path>\0<new_path>\0"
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

  jq -n \
    --argjson total "$total" \
    --argjson limit "$MAX_COMMIT_LINES" \
    --argjson files "$files_json" \
    --argjson excluded "$excluded_json" \
    --argjson excluded_deleted "$excluded_deleted_json" \
    '{total_lines: $total, limit: $limit, files: $files, excluded_generated: $excluded, excluded_deleted: $excluded_deleted}'
}

check_staged_size() {
  local amend="${1:-0}"
  local tmp_stat tmp_deleted
  tmp_stat="$(mktemp -t pr-numstat-XXXXXX)"
  tmp_deleted="$(mktemp -t pr-deleted-XXXXXX)"
  if [[ "$amend" -eq 1 ]]; then
    if git rev-parse --verify HEAD~1 >/dev/null 2>&1; then
      git -c core.quotepath=false diff --cached --numstat -M -z HEAD~1 > "$tmp_stat"
      git -c core.quotepath=false diff --cached --diff-filter=D --name-only -M -z HEAD~1 > "$tmp_deleted"
    else
      local empty_tree
      empty_tree="$(git hash-object -t tree /dev/null)"
      git -c core.quotepath=false diff --cached --numstat -M -z "$empty_tree" > "$tmp_stat"
      git -c core.quotepath=false diff --cached --diff-filter=D --name-only -M -z "$empty_tree" > "$tmp_deleted"
    fi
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

check_working_tree_clean() {
  local status
  status="$(git status --porcelain --untracked-files=no)"
  if [[ -n "$status" ]]; then
    fail "Tracked working tree has uncommitted changes:
${status}"
  fi
}

check_pr_constraints() {
  local base_ref="$1"
  local branch head_sha log_out
  branch="$(git_current_branch)"
  validate_branch_name "$branch"
  check_working_tree_clean

  log_out="$(git log --format='%H	%s' "${base_ref}..HEAD")"
  if [[ -z "$log_out" ]]; then
    fail "No commits found in '${base_ref}..HEAD'."
  fi

  local commits_json="[]"
  local oversized_msg=""
  local count=0
  local sha subject numstat summary lines excluded_json

  local tmp_stat tmp_deleted
  tmp_stat="$(mktemp -t pr-commit-numstat-XXXXXX)"
  tmp_deleted="$(mktemp -t pr-commit-deleted-XXXXXX)"
  while IFS=$'\t' read -r sha subject; do
    [[ -z "$sha" ]] && continue
    count=$((count + 1))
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

  if (( count > MAX_PR_COMMITS )); then
    local listing
    listing="$(jq -r '.[] | "  - \(.sha) (\(.lines) lines) \(.subject)"' <<<"$commits_json")"
    fail "PR has ${count} commits (limit: <= ${MAX_PR_COMMITS}). Split into separate or stacked PRs.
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

scan_secrets_file() {
  local file="$1"
  local findings=""
  local matches rule pattern

  check_pattern() {
    local r="$1"
    local p="$2"
    local flags="${3:-}"
    local out rc=0
    if [[ "$flags" == "i" ]]; then
      out="$(grep -Eni -e "$p" "$file" 2>/dev/null)" || rc=$?
    else
      out="$(grep -En -e "$p" "$file" 2>/dev/null)" || rc=$?
    fi
    if (( rc > 1 )); then
      fail "Secret scan failed while running grep for rule '${r}' (exit code ${rc})."
    fi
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
  pi --list-models 2>/dev/null | grep -Eq '^zai[[:space:]]+glm-5\.4([[:space:]]|$)' || return 1
  pi auth check --no-refresh --model zai/glm-5.4 >/dev/null 2>&1 || return 1
  return 0
}

run_glm_for_dir() {
  local review_dir="$1"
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

resolve_repo_slug() {
  local url slug
  url="$(git remote get-url origin 2>/dev/null)" || fail "Could not get git remote 'origin' URL."
  slug="$(sed -E 's#\.git$##; s#.*github\.com[:/]([^/]+/[^/]+)$#\1#' <<<"$url")"
  if [[ "$slug" == "$url" || "$slug" != */* ]]; then
    fail "Could not parse GitHub owner/repo from origin URL: ${url}"
  fi
  printf '%s\n' "$slug"
}

run_gh() {
  command -v "$GH_BIN" >/dev/null 2>&1 || fail "gh CLI not found on PATH (${GH_BIN})."
  "$GH_BIN" "$@"
}

stamp_path() {
  printf '%s/%s\n' "$(git_dir)" "$STAMP_FILENAME"
}

verify_review_stamp() {
  local base_ref="$1"
  local head_sha="$2"
  local expected_base_sha="$3"
  local sp stamp_head stamp_base stamp_base_sha
  sp="$(stamp_path)"
  [[ -f "$sp" ]] || fail "Pre-PR review stamp not found. Run 'review-prep', complete subagent review, and run 'review-complete' first."
  stamp_head="$(jq -r '.head_sha // ""' "$sp")"
  stamp_base="$(jq -r '.base_ref // ""' "$sp")"
  stamp_base_sha="$(jq -r '.base_sha // ""' "$sp")"
  if [[ "$stamp_head" != "$head_sha" ]]; then
    fail "Review stamp HEAD (${stamp_head}) does not match current HEAD (${head_sha}). Re-run review verification for the latest commits."
  fi
  if [[ "$stamp_base" != "$base_ref" ]]; then
    fail "Review stamp base_ref (${stamp_base}) does not match requested base (${base_ref})."
  fi
  if [[ -z "$stamp_base_sha" || "$stamp_base_sha" != "$expected_base_sha" ]]; then
    fail "Review stamp base_sha (${stamp_base_sha:-missing}) does not match target base SHA (${expected_base_sha}). Fetch origin and re-verify against the latest remote base."
  fi
  cat "$sp"
}

# --- Subcommands ---

cmd_branch() {
  local author="" feature="" start_point=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --start-point) require_arg "$1" $#; start_point="$2"; shift 2 ;;
      -*) fail "Unknown option for branch: $1" ;;
      *)
        if [[ -z "$author" ]]; then author="$1"
        elif [[ -z "$feature" ]]; then feature="$1"
        else fail "Unexpected argument: $1"
        fi
        shift
        ;;
    esac
  done
  [[ -n "$author" && -n "$feature" ]] || fail "Usage: pr.sh branch <author> <feature-name> [--start-point <ref>]"
  local branch="${author}/${feature}"
  validate_branch_name "$branch"
  if [[ -n "$start_point" ]]; then
    git checkout -b "$branch" "$start_point" >&2 || fail "Failed to create branch ${branch}"
  else
    git checkout -b "$branch" >&2 || fail "Failed to create branch ${branch}"
  fi
  jq -n --arg branch "$branch" '{ok: true, branch: $branch}'
}

cmd_check_staged() {
  local amend=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --amend) amend=1; shift ;;
      *) fail "Unknown option for check-staged: $1" ;;
    esac
  done
  local branch summary
  branch="$(git_current_branch)"
  validate_branch_name "$branch"
  summary="$(check_staged_size "$amend")"
  jq --arg branch "$branch" '{ok: true, branch: $branch} + .' <<<"$summary"
}

cmd_commit() {
  local amend=0 message=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--message) require_arg "$1" $#; message="$2"; shift 2 ;;
      --amend) amend=1; shift ;;
      *) fail "Unknown option for commit: $1" ;;
    esac
  done
  local branch summary head_sha
  branch="$(git_current_branch)"
  validate_branch_name "$branch"
  summary="$(check_staged_size "$amend")"

  local commit_args=(commit)
  if [[ "$amend" -eq 1 ]]; then
    commit_args+=(--amend)
  fi
  if [[ -n "$message" ]]; then
    commit_args+=(-m "$message")
  elif [[ "$amend" -eq 1 ]]; then
    commit_args+=(--no-edit)
  else
    fail "Provide -m <message> (or --amend to reuse the message)."
  fi

  git "${commit_args[@]}" >&2 || fail "git commit failed."
  head_sha="$(git_head_sha)"
  jq --arg branch "$branch" --arg head_sha "$head_sha" '{ok: true, branch: $branch, head_sha: $head_sha} + .' <<<"$summary"
}

cmd_check_pr() {
  local base=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base) require_arg "$1" $#; base="$2"; shift 2 ;;
      *) fail "Unknown option for check-pr: $1" ;;
    esac
  done
  local base_ref info
  base_ref="$(resolve_base_ref "$base")"
  info="$(check_pr_constraints "$base_ref")"
  jq '{ok: true} + .' <<<"$info"
}

cmd_review_prep() {
  local intent="" intent_file="" base="" run_glm=0 allow_secrets=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --intent) require_arg "$1" $#; intent="$2"; shift 2 ;;
      --intent-file) require_arg "$1" $#; intent_file="$2"; shift 2 ;;
      --base) require_arg "$1" $#; base="$2"; shift 2 ;;
      --run-glm) run_glm=1; shift ;;
      --allow-secret-matches) allow_secrets=1; shift ;;
      *) fail "Unknown option for review-prep: $1" ;;
    esac
  done

  local base_ref prepared_base_sha pr_info head_sha
  base_ref="$(resolve_base_ref "$base")"
  prepared_base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  pr_info="$(check_pr_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$pr_info")"

  if [[ -n "$intent_file" ]]; then
    [[ -f "$intent_file" ]] || fail "Intent file not found: ${intent_file}"
    intent="$(cat "$intent_file")"
  fi
  [[ -n "${intent//[$'\t\r\n ']/}" ]] || fail "Provide non-empty --intent or --intent-file."

  local review_dir input_path
  review_dir="$(mktemp -d -t pr-review-XXXXXX)"
  input_path="${review_dir}/review-input.md"

  {
    printf '# PR 사전 리뷰 요청\n\n'
    printf '1. 변경 의도 부합 여부: 사용자의 요청과 요구사항을 빠짐없이 충족하는지, 의도에서 벗어나거나 불필요하게 확장한 부분이 없는지 먼저 판단하세요.\n'
    printf '2. 결함과 품질: 회귀, 잘못된 결과, 오류 처리 누락, 데이터 정합성, 호환성, 실질적인 테스트 누락을 검토하세요.\n'
    printf '각 지적에 중요도, 파일과 줄, 발생 조건, 실제 영향, 최소 수정 방향을 적고, 지적이 없으면 없다고 답하세요.\n\n'
    printf '## 변경 의도\n%s\n\n' "$intent"
    printf '## 커밋 목록\n'
    git log --oneline "${prepared_base_sha}..HEAD"
    printf '\n## Diff\n```diff\n'
    git diff "${prepared_base_sha}...HEAD"
    printf '\n```\n'
  } > "$input_path"

  local findings secret_scan="passed"
  findings="$(scan_secrets_file "$input_path")"
  if [[ -n "$findings" ]]; then
    if [[ "$allow_secrets" -eq 0 ]]; then
      rm -rf "$review_dir"
      fail "Secret/sensitive pattern detected in review input (${findings}). Remove or redact sensitive data before review."
    fi
    secret_scan="bypassed"
  fi

  local glm_status="not_requested"
  local glm_review=""
  if [[ "$run_glm" -eq 1 ]]; then
    glm_status="$(run_glm_for_dir "$review_dir")"
    if [[ "$glm_status" == "completed" ]]; then
      glm_review="${review_dir}/glm-review.md"
    fi
  fi

  local created_at state_json
  created_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  state_json="$(jq -n \
    --arg review_dir "$review_dir" \
    --arg review_input "$input_path" \
    --arg glm_review "$glm_review" \
    --arg glm_status "$glm_status" \
    --arg base_ref "$base_ref" \
    --arg prepared_base_sha "$prepared_base_sha" \
    --arg prepared_head_sha "$head_sha" \
    --arg secret_scan "$secret_scan" \
    --arg created_at "$created_at" \
    '{
      review_dir: $review_dir,
      review_input: $review_input,
      glm_review: (if $glm_review == "" then null else $glm_review end),
      glm_status: $glm_status,
      base_ref: $base_ref,
      prepared_base_sha: $prepared_base_sha,
      prepared_head_sha: $prepared_head_sha,
      secret_scan: $secret_scan,
      created_at: $created_at
    }')"
  printf '%s\n' "$state_json" > "${review_dir}/review-state.json"
  jq '{ok: true} + .' <<<"$state_json"
}

cmd_review_glm() {
  local review_dir=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
      *) fail "Unknown option for review-glm: $1" ;;
    esac
  done
  [[ -n "$review_dir" && -f "${review_dir}/review-state.json" ]] || fail "Invalid review directory (missing review-state.json): ${review_dir}"

  local glm_status glm_review=""
  glm_status="$(run_glm_for_dir "$review_dir")"
  if [[ "$glm_status" == "completed" ]]; then
    glm_review="${review_dir}/glm-review.md"
  fi

  local updated
  updated="$(jq \
    --arg glm_status "$glm_status" \
    --arg glm_review "$glm_review" \
    '.glm_status = $glm_status | .glm_review = (if $glm_review == "" then null else $glm_review end)' \
    "${review_dir}/review-state.json")"
  printf '%s\n' "$updated" > "${review_dir}/review-state.json"

  jq -n \
    --arg review_dir "$review_dir" \
    --arg glm_status "$glm_status" \
    --arg glm_review "$glm_review" \
    '{ok: true, review_dir: $review_dir, glm_status: $glm_status, glm_review: (if $glm_review == "" then null else $glm_review end)}'
}

cmd_review_complete() {
  local review_dir="" note="" subagent_file="" keep_dir=0 allow_glm_failure=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir) require_arg "$1" $#; review_dir="$2"; shift 2 ;;
      --note) require_arg "$1" $#; note="$2"; shift 2 ;;
      --subagent-review-file) require_arg "$1" $#; subagent_file="$2"; shift 2 ;;
      --keep-dir) keep_dir=1; shift ;;
      --allow-glm-failure) allow_glm_failure=1; shift ;;
      *) fail "Unknown option for review-complete: $1" ;;
    esac
  done
  [[ -n "$review_dir" && -f "${review_dir}/review-state.json" && -f "${review_dir}/review-input.md" ]] \
    || fail "Invalid review directory (missing review-state.json or review-input.md): ${review_dir}"
  [[ -n "${note//[$'\t\r\n ']/}" ]] || fail "Provide --note summarizing the subagent + GLM review verification outcome."

  if [[ -z "$subagent_file" ]]; then
    subagent_file="${review_dir}/subagent-review.md"
  fi
  [[ -s "$subagent_file" ]] \
    || fail "Required subagent review output not found or empty: ${subagent_file}. Save the subagent review result there (or pass --subagent-review-file) before completing review."

  local state_file="${review_dir}/review-state.json"
  local base_ref prepared_base_sha prepared_head glm_status secret_scan
  base_ref="$(jq -r '.base_ref' "$state_file")"
  prepared_base_sha="$(jq -r '.prepared_base_sha // ""' "$state_file")"
  prepared_head="$(jq -r '.prepared_head_sha' "$state_file")"
  glm_status="$(jq -r '.glm_status' "$state_file")"
  secret_scan="$(jq -r '.secret_scan' "$state_file")"

  if [[ "$glm_status" == "not_requested" ]]; then
    fail "GLM 5.4 review has not been run yet (glm_status=not_requested). Run 'review-glm --dir ${review_dir}' first so status is 'completed' or 'skipped_unavailable'."
  fi
  if [[ "$glm_status" == "failed" && "$allow_glm_failure" -eq 0 ]]; then
    fail "GLM 5.4 review failed (see ${review_dir}/glm-error.log). Re-run 'review-glm --dir ${review_dir}' or pass --allow-glm-failure with explanation in --note."
  fi

  local pr_info head_sha base_sha branch verified_at sp stamp_json cleaned="false"
  pr_info="$(check_pr_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$pr_info")"
  base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  if [[ -z "$prepared_base_sha" || "$base_sha" != "$prepared_base_sha" ]]; then
    fail "Base ref '${base_ref}' changed since review-prep (prepared=${prepared_base_sha:-missing}, current=${base_sha}). Re-run 'review-prep' against the updated base before completing review."
  fi
  branch="$(jq -r '.branch' <<<"$pr_info")"

  if [[ "$head_sha" != "$prepared_head" ]]; then
    local rescan_file rescan_findings
    rescan_file="$(mktemp -t pr-rescan-XXXXXX)"
    {
      git log --oneline "${base_ref}..HEAD"
      git diff "${base_ref}...HEAD"
    } > "$rescan_file"
    rescan_findings="$(scan_secrets_file "$rescan_file")"
    rm -f "$rescan_file"
    if [[ -n "$rescan_findings" ]]; then
      fail "Secret/sensitive pattern detected in updated HEAD diff (${rescan_findings}). Remove or redact before completing review."
    fi
    secret_scan="passed_rescan"
  fi

  verified_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  sp="$(stamp_path)"

  stamp_json="$(jq -n \
    --arg head_sha "$head_sha" \
    --arg prepared_head_sha "$prepared_head" \
    --arg base_ref "$base_ref" \
    --arg base_sha "$base_sha" \
    --arg branch "$branch" \
    --arg glm_status "$glm_status" \
    --arg secret_scan "$secret_scan" \
    --arg note "$note" \
    --arg verified_at "$verified_at" \
    '{
      head_sha: $head_sha,
      prepared_head_sha: $prepared_head_sha,
      base_ref: $base_ref,
      base_sha: $base_sha,
      branch: $branch,
      glm_status: $glm_status,
      secret_scan: $secret_scan,
      note: $note,
      verified_at: $verified_at
    }')"
  printf '%s\n' "$stamp_json" > "$sp"

  if [[ "$keep_dir" -eq 0 ]]; then
    rm -rf "$review_dir"
    cleaned="true"
  fi

  jq \
    --arg stamp_file "$sp" \
    --argjson cleaned "$cleaned" \
    '{ok: true, stamp_file: $stamp_file, cleaned_review_dir: $cleaned} + .' <<<"$stamp_json"
}

cmd_create() {
  local title="" body="" body_file="" base="" base_branch="" force_lease=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --title) require_arg "$1" $#; title="$2"; shift 2 ;;
      --body) require_arg "$1" $#; body="$2"; shift 2 ;;
      --body-file) require_arg "$1" $#; body_file="$2"; shift 2 ;;
      --base) require_arg "$1" $#; base="$2"; shift 2 ;;
      --base-branch) require_arg "$1" $#; base_branch="$2"; shift 2 ;;
      --force-with-lease) force_lease=1; shift ;;
      --draft) fail "--draft is forbidden by the PR workflow. Create an open PR." ;;
      *) fail "Unknown option for create: $1" ;;
    esac
  done
  [[ -n "$title" ]] || fail "Provide --title <PR title>."

  local base_ref target_base_branch local_base_sha remote_base_sha pr_info head_sha branch stamp_json
  if [[ -n "$base_branch" && -z "$base" ]]; then
    if git rev-parse --verify "origin/${base_branch}" >/dev/null 2>&1; then
      base="origin/${base_branch}"
    else
      base="$base_branch"
    fi
  fi
  base_ref="$(resolve_base_ref "$base")"
  target_base_branch="${base_ref#origin/}"
  if [[ -n "$base_branch" && "$base_branch" != "$target_base_branch" ]]; then
    fail "Mismatch between --base (${base_ref} -> ${target_base_branch}) and --base-branch (${base_branch}). Use a single matching base."
  fi

  local_base_sha="$(git rev-parse "$base_ref" 2>/dev/null)" || fail "Failed to resolve base ref SHA: ${base_ref}"
  remote_base_sha="$(git ls-remote origin "refs/heads/${target_base_branch}" 2>/dev/null | awk 'NR==1 {print $1}')" \
    || fail "Failed to query remote base branch 'origin/${target_base_branch}'."
  [[ -n "$remote_base_sha" ]] || fail "Remote base branch 'refs/heads/${target_base_branch}' not found on origin."
  if [[ "$local_base_sha" != "$remote_base_sha" ]]; then
    fail "Local base ref '${base_ref}' (${local_base_sha}) differs from origin/${target_base_branch} (${remote_base_sha}). Run 'git fetch origin ${target_base_branch}' and re-run review-prep/create with '--base origin/${target_base_branch}' (or update your local '${target_base_branch}' branch)."
  fi

  pr_info="$(check_pr_constraints "$base_ref")"
  head_sha="$(jq -r '.head_sha' <<<"$pr_info")"
  branch="$(jq -r '.branch' <<<"$pr_info")"
  stamp_json="$(verify_review_stamp "$base_ref" "$head_sha" "$remote_base_sha")"

  if [[ -n "$body_file" ]]; then
    [[ -f "$body_file" ]] || fail "Body file not found: ${body_file}"
    body="$(cat "$body_file")"
  fi
  [[ -n "${body//[$'\t\r\n ']/}" ]] || fail "PR body cannot be empty. Provide --body or --body-file."

  if [[ "$force_lease" -eq 1 ]]; then
    git push --force-with-lease -u origin HEAD >&2 || fail "git push --force-with-lease failed."
  else
    git push -u origin HEAD >&2 || fail "git push failed."
  fi

  local create_args=(pr create --base "$target_base_branch" --title "$title" --body "$body")

  local pr_out pr_url pr_number=""
  pr_out="$(run_gh "${create_args[@]}")" || fail "gh pr create failed."
  pr_url="$(tail -n 1 <<<"$pr_out" | tr -d '\r')"
  if [[ "$pr_url" =~ /pull/([0-9]+)$ ]]; then
    pr_number="${BASH_REMATCH[1]}"
  fi

  local am_enabled="false" am_strategy="" am_error=""
  if [[ -n "$pr_number" ]]; then
    local strat err_out
    for strat in --merge --squash; do
      if err_out="$(run_gh pr merge "$pr_number" --auto "$strat" 2>&1)"; then
        am_enabled="true"
        am_strategy="${strat#--}"
        am_error=""
        break
      else
        am_error="$err_out"
      fi
    done
  else
    am_error="Could not parse PR number from gh pr create output: ${pr_url}"
  fi

  jq -n \
    --arg pr_url "$pr_url" \
    --arg pr_number "$pr_number" \
    --arg branch "$branch" \
    --arg head_sha "$head_sha" \
    --argjson am_enabled "$am_enabled" \
    --arg am_strategy "$am_strategy" \
    --arg am_error "$am_error" \
    --argjson review_stamp "$stamp_json" \
    '{
      ok: true,
      pr_url: $pr_url,
      pr_number: (if $pr_number == "" then null else ($pr_number | tonumber) end),
      branch: $branch,
      head_sha: $head_sha,
      auto_merge: {
        enabled: $am_enabled,
        strategy: (if $am_strategy == "" then null else $am_strategy end),
        error: (if $am_error == "" then null else $am_error end)
      },
      review_stamp: $review_stamp
    }'
}

cmd_status() {
  local pr_number=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -*) fail "Unknown option for status: $1" ;;
      *)
        if [[ -z "$pr_number" ]]; then pr_number="$1"
        else fail "Unexpected argument: $1"
        fi
        shift
        ;;
    esac
  done
  [[ "$pr_number" =~ ^[0-9]+$ ]] || fail "Usage: pr.sh status <pr-number>"

  local slug owner repo view_json inline_raw inline_json gql_query gql_json
  slug="$(resolve_repo_slug)"
  owner="${slug%%/*}"
  repo="${slug#*/}"

  view_json="$(run_gh pr view "$pr_number" --json number,url,state,reviewDecision,reviews,comments,headRefOid,mergeStateStatus)" \
    || fail "gh pr view failed."

  inline_raw="$(run_gh api "repos/${slug}/pulls/${pr_number}/comments" --paginate)" \
    || fail "gh api pulls comments failed."
  inline_json="$(jq -s 'if length == 0 then [] else add end' <<<"${inline_raw:-[]}")"

  gql_query='query($owner:String!, $repo:String!, $number:Int!) { repository(owner:$owner, name:$repo) { pullRequest(number:$number) { reviewThreads(first:100) { pageInfo { hasNextPage } nodes { id isResolved isOutdated path line comments(first:20) { nodes { databaseId author { login } body createdAt } } } } } } }'
  gql_json="$(run_gh api graphql -f "query=${gql_query}" -f "owner=${owner}" -f "repo=${repo}" -F "number=${pr_number}")" \
    || fail "gh api graphql failed."

  if jq -e '(.errors != null and (.errors | length) > 0) or (.data.repository.pullRequest == null)' <<<"$gql_json" >/dev/null 2>&1; then
    fail "gh api graphql returned errors or null pullRequest: $(jq -c '.errors // "pullRequest is null"' <<<"$gql_json")"
  fi
  if jq -e '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage == true' <<<"$gql_json" >/dev/null 2>&1; then
    fail "PR has more than 100 reviewThreads; paginate reviewThreads before evaluating completion."
  fi

  jq -n \
    --arg repo "$slug" \
    --argjson pr_number "$pr_number" \
    --argjson view "$view_json" \
    --argjson inline "$inline_json" \
    --argjson gql "$gql_json" \
    '
    ($gql.data.repository.pullRequest.reviewThreads.nodes // []) as $threads |
    [$threads[] | select(.isResolved | not)] as $unresolved |
    ($view.state // "") as $state |
    ($view.reviewDecision // "") as $decision |
    (
      if ($state == "MERGED" or $state == "CLOSED") then {done: true, reason: ($state | ascii_downcase)}
      elif ($decision == "APPROVED" and ($unresolved | length) == 0) then {done: true, reason: "approved_and_resolved"}
      else {done: false, reason: "pending"}
      end
    ) as $status |
    {
      ok: true,
      repo: $repo,
      pr_number: $pr_number,
      url: $view.url,
      state: $view.state,
      reviewDecision: $view.reviewDecision,
      mergeStateStatus: $view.mergeStateStatus,
      headRefOid: $view.headRefOid,
      done: $status.done,
      done_reason: $status.reason,
      unresolved_thread_count: ($unresolved | length),
      unresolved_threads: $unresolved,
      inline_comment_count: ($inline | length),
      inline_comments: [$inline[] | {id: .id, path: .path, line: .line, author: (.user.login // null), body: .body, created_at: .created_at, in_reply_to_id: (.in_reply_to_id // null)}],
      reviews: ($view.reviews // []),
      issue_comments: ($view.comments // [])
    }'
}

cmd_reply() {
  local pr_number="" comment_id="" body=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --comment-id) require_arg "$1" $#; comment_id="$2"; shift 2 ;;
      --body) require_arg "$1" $#; body="$2"; shift 2 ;;
      -*) fail "Unknown option for reply: $1" ;;
      *)
        if [[ -z "$pr_number" ]]; then pr_number="$1"
        else fail "Unexpected argument: $1"
        fi
        shift
        ;;
    esac
  done
  [[ "$pr_number" =~ ^[0-9]+$ && "$comment_id" =~ ^[0-9]+$ && -n "$body" ]] \
    || fail "Usage: pr.sh reply <pr-number> --comment-id <id> --body <text>"

  local slug res
  slug="$(resolve_repo_slug)"
  res="$(run_gh api "repos/${slug}/pulls/${pr_number}/comments/${comment_id}/replies" -f "body=${body}")" \
    || fail "Failed to post reply."
  jq '{ok: true, reply_id: .id, url: .html_url}' <<<"$res"
}

cmd_rereview() {
  local pr_number="" reviewer="@dobby-indent"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --reviewer) require_arg "$1" $#; reviewer="$2"; shift 2 ;;
      -*) fail "Unknown option for rereview: $1" ;;
      *)
        if [[ -z "$pr_number" ]]; then pr_number="$1"
        else fail "Unexpected argument: $1"
        fi
        shift
        ;;
    esac
  done
  [[ "$pr_number" =~ ^[0-9]+$ ]] || fail "Usage: pr.sh rereview <pr-number> [--reviewer @dobby-indent]"

  local body="${reviewer} 재리뷰"
  local out
  out="$(run_gh pr comment "$pr_number" --body "$body")" || fail "Failed to post re-review comment."
  jq -n --argjson pr_number "$pr_number" --arg body "$body" --arg output "$out" \
    '{ok: true, pr_number: $pr_number, body: $body, output: $output}'
}

main() {
  ensure_jq
  local cmd="${1:-}"
  [[ -n "$cmd" ]] || fail "Usage: pr.sh <branch|check-staged|commit|check-pr|review-prep|review-glm|review-complete|create|status|reply|rereview> [options]"
  shift

  case "$cmd" in
    branch) cmd_branch "$@" ;;
    check-staged) cmd_check_staged "$@" ;;
    commit) cmd_commit "$@" ;;
    check-pr) cmd_check_pr "$@" ;;
    review-prep) cmd_review_prep "$@" ;;
    review-glm) cmd_review_glm "$@" ;;
    review-complete) cmd_review_complete "$@" ;;
    create) cmd_create "$@" ;;
    status) cmd_status "$@" ;;
    reply) cmd_reply "$@" ;;
    rereview) cmd_rereview "$@" ;;
    *) fail "Unknown subcommand: ${cmd}" ;;
  esac
}

main "$@"
