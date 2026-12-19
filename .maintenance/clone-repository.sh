#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 2 ]]; then
	echo "Usage: clone-repository.sh <destination> <clone_url>" >&2
	exit 1
fi

destination="$1"
clone_url="$2"

printf "Fetching \033[32m%s\033[0m...\n" "${destination}"
CLONE_ARGS=()
if [[ ( -n "${CI:-}" || -n "${GITHUB_ACTION:-}" ) && -z "${WP_CLI_DEV_FULL_CLONE:-}" ]]; then
	CLONE_ARGS+=(--depth 1 --single-branch)
fi
git clone ${CLONE_ARGS[@]+"${CLONE_ARGS[@]}"} "${clone_url}" "${destination}"
