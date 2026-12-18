#!/usr/bin/env bash
# Pre-merge independent review lifecycle: prep, glm, complete.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"
# shellcheck source=review-prep.sh
source "${SCRIPT_DIR}/review-prep.sh"
# shellcheck source=review-complete.sh
source "${SCRIPT_DIR}/review-complete.sh"

sub="${1:-}"
if [[ -z "$sub" || "$sub" == "-h" || "$sub" == "--help" ]]; then
  cat <<'EOF'
Usage: review.sh <prep|glm|complete> [options]
  prep     --intent "<text>" [--intent-file <path>] [--base <ref>] [--run-glm] [--allow-secret-matches]
  glm      --dir <review_dir>
  complete --dir <review_dir> --note "<summary>" [--subagent-review-file <path>] [--keep-dir] [--allow-glm-failure]
EOF
  exit 0
fi
shift
ensure_jq

case "$sub" in
  prep) cmd_prep "$@" ;;
  glm) cmd_glm "$@" ;;
  complete) cmd_complete "$@" ;;
  *) fail "Unknown review.sh subcommand: ${sub}. Expected prep, glm, or complete." ;;
esac
