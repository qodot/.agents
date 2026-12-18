#!/usr/bin/env bash
# Create a feature branch (<author>/<feature-name>), blocking protected names.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ensure_jq

author=""
feature=""
start_point=""
from_origin=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      printf 'Usage: branch.sh <author> <feature-name> [--start-point <ref>] [--from-origin]\n'
      exit 0
      ;;
    --start-point) require_arg "$1" $#; start_point="$2"; shift 2 ;;
    --from-origin) from_origin=1; shift ;;
    -*) fail "Unknown option for branch.sh: $1" ;;
    *)
      if [[ -z "$author" ]]; then author="$1"
      elif [[ -z "$feature" ]]; then feature="$1"
      else fail "Unexpected argument: $1"
      fi
      shift
      ;;
  esac
done

[[ -n "$author" && -n "$feature" ]] || fail "Usage: branch.sh <author> <feature-name> [--start-point <ref>] [--from-origin]"

branch="${author}/${feature}"
validate_branch_name "$branch"

if [[ "$from_origin" -eq 1 && -z "$start_point" ]]; then
  base_ref="$(resolve_base_ref)"
  base_branch="${base_ref#origin/}"
  if has_origin_remote; then
    git fetch origin "$base_branch" >&2 || fail "Failed to fetch origin/${base_branch}."
    start_point="origin/${base_branch}"
  else
    start_point="$base_ref"
  fi
fi

if [[ -n "$start_point" ]]; then
  git checkout -b "$branch" "$start_point" >&2 || fail "Failed to create branch ${branch}"
else
  git checkout -b "$branch" >&2 || fail "Failed to create branch ${branch}"
fi

jq -n --arg branch "$branch" --arg start_point "${start_point:-HEAD}" '{ok: true, branch: $branch, start_point: $start_point}'
