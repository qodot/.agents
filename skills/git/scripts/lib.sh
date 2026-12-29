#!/usr/bin/env bash
# Shared helper entrypoint for `git` skill workflow scripts.

_GIT_LIB_DIR="$(CDPATH= cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib-core.sh
source "${_GIT_LIB_DIR}/lib-core.sh"
# shellcheck source=lib-git.sh
source "${_GIT_LIB_DIR}/lib-git.sh"
# shellcheck source=lib-diff.sh
source "${_GIT_LIB_DIR}/lib-diff.sh"
# shellcheck source=lib-branch.sh
source "${_GIT_LIB_DIR}/lib-branch.sh"
# shellcheck source=lib-review.sh
source "${_GIT_LIB_DIR}/lib-review.sh"
