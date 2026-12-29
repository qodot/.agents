#!/usr/bin/env bash
# Pre-merge independent review lifecycle: prep, complete.

set -euo pipefail
SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"
# shellcheck source=review-prep.sh
source "${SCRIPT_DIR}/review-prep.sh"
# shellcheck source=review-complete.sh
source "${SCRIPT_DIR}/review-complete.sh"

sub="${1:-}"
if [[ -z "$sub" || "$sub" == "-h" || "$sub" == "--help" ]]; then
  cat <<'EOF'
Usage: review.sh <prep|complete> [options]
  prep     --intent "<text>" [--intent-file <path>] [--base <ref>] [--no-push] [--allow-secret-matches]
  complete --dir <review_dir> --note "<summary>" [--review-file <path>] [--profile-id <id>] [--session-id <id>] [--allow-no-session] [--allow-secret-matches] [--keep-dir]
EOF
  exit 0
fi
shift
ensure_jq

case "$sub" in
  prep) cmd_prep "$@" ;;
  complete) cmd_complete "$@" ;;
  *) fail "Unknown review.sh subcommand: ${sub}. Expected prep or complete." ;;
esac
