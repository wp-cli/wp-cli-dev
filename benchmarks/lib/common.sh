#!/usr/bin/env bash
set -euo pipefail

BENCH_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "${BENCH_ROOT}/.." && pwd)"
RUNTIME_DIR="${BENCH_ROOT}/.runtime"
BUNDLE_DIR="${RUNTIME_DIR}/bundle"
GOLDEN_SITE_DIR="${RUNTIME_DIR}/golden/site"
GOLDEN_SQL="${RUNTIME_DIR}/golden/fixture.sql"
WORK_DIR="${RUNTIME_DIR}/work"
SITE_DIR="${WORK_DIR}/site"
OUTPUT_DIR="${WORK_DIR}/out"
BENCH_CACHE_DIR="${RUNTIME_DIR}/cache"

BENCH_DB_NAME="${BENCH_DB_NAME:-wt_cli_bench}"
BENCH_DB_USER="${BENCH_DB_USER:-agent}"
BENCH_DB_PASS="${BENCH_DB_PASS:-}"
BENCH_DB_HOST="${BENCH_DB_HOST:-localhost}"

mysql_cmd() {
	local args=(-u "${BENCH_DB_USER}" -h "${BENCH_DB_HOST}")
	if [[ -n "${BENCH_DB_PASS}" ]]; then
		args+=(-p"${BENCH_DB_PASS}")
	fi
	mysql "${args[@]}" "$@"
}

db_query() {
	local sql="$1"
	mysql_cmd -N -B "${BENCH_DB_NAME}" -e "${sql}"
}

now_ns() {
	date +%s%N
}

assert_eq() {
	local expected="$1"
	local actual="$2"
	local msg="$3"
	if [[ "${expected}" != "${actual}" ]]; then
		echo "ASSERTION FAILED: ${msg} (expected='${expected}', actual='${actual}')" >&2
		return 1
	fi
}

assert_file_contains() {
	local file="$1"
	local expected="$2"
	local msg="$3"
	if ! grep -Fq -- "${expected}" "${file}"; then
		echo "ASSERTION FAILED: ${msg} (file '${file}' missing '${expected}')" >&2
		return 1
	fi
}

assert_file_not_contains() {
	local file="$1"
	local unexpected="$2"
	local msg="$3"
	if grep -Fq -- "${unexpected}" "${file}"; then
		echo "ASSERTION FAILED: ${msg} (file '${file}' unexpectedly contains '${unexpected}')" >&2
		return 1
	fi
}

# Stop any stray WP-CLI background worker processes bound to our isolated runtime dir.
cleanup_isolated_workers() {
	local runtime_sock_dir="$1"
	if [[ -d "${runtime_sock_dir}" ]]; then
		while IFS= read -r -d '' pidfile; do
			local pid
			pid="$(cat "${pidfile}" 2>/dev/null || true)"
			if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
				kill "${pid}" 2>/dev/null || true
				for _ in 1 2 3 4 5; do
					kill -0 "${pid}" 2>/dev/null || break
					sleep 0.02
				done
				kill -9 "${pid}" 2>/dev/null || true
			fi
		done < <(find "${runtime_sock_dir}" -type f -name '*.pid' -print0 2>/dev/null)
	fi
}

# Guard against accidentally dropping an unrelated database.
assert_safe_bench_db() {
	if [[ ! "${BENCH_DB_NAME}" =~ ^wt_cli_bench[A-Za-z0-9_]*$ ]]; then
		echo "ERROR: Refusing destructive reset on BENCH_DB_NAME='${BENCH_DB_NAME}'. Name must start with 'wt_cli_bench'." >&2
		return 1
	fi

	local db_exists
	db_exists="$(mysql_cmd -N -B -e "SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = '${BENCH_DB_NAME}';")"
	if [[ -n "${db_exists}" ]]; then
		local table_count
		table_count="$(mysql_cmd -N -B -e "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = '${BENCH_DB_NAME}';")"
		if [[ "${table_count}" -gt 0 ]]; then
			local has_marker
			has_marker="$(mysql_cmd -N -B "${BENCH_DB_NAME}" -e "SELECT option_value FROM wp_options WHERE option_name = '_wp_cli_bench_fixture' LIMIT 1;" 2>/dev/null || true)"
			if [[ "${has_marker}" != "1" ]]; then
				echo "ERROR: Existing database '${BENCH_DB_NAME}' lacks '_wp_cli_bench_fixture=1' ownership marker; refusing DROP DATABASE." >&2
				echo "If this database was left behind by an interrupted benchmark run, drop it manually after verifying its contents:" >&2
				echo "  mysql -u '${BENCH_DB_USER}' -h '${BENCH_DB_HOST}' -e \"DROP DATABASE \\\`${BENCH_DB_NAME}\\\`;\"" >&2
				return 1
			fi
		fi
	fi
}

reset_fixture_state() {
	local iter_runtime_dir="$1"

	cleanup_isolated_workers "${iter_runtime_dir}"
	assert_safe_bench_db

	if [[ ! -f "${GOLDEN_SITE_DIR}/wp-config.php" ]] || ! grep -Fq "'${BENCH_DB_NAME}'" "${GOLDEN_SITE_DIR}/wp-config.php"; then
		echo "ERROR: Golden wp-config.php is missing or its DB_NAME does not match BENCH_DB_NAME='${BENCH_DB_NAME}'. Re-run setup.sh --rebuild-fixture." >&2
		return 1
	fi

	# Restore database to exact golden snapshot.
	mysql_cmd -e "DROP DATABASE IF EXISTS \`${BENCH_DB_NAME}\`; CREATE DATABASE \`${BENCH_DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
	mysql_cmd "${BENCH_DB_NAME}" < "${GOLDEN_SQL}"

	# Restore site directory to exact golden state.
	# WordPress core files are immutable during scenarios; copy fresh if missing,
	# and always restore mutable config/content/root files cleanly.
	if [[ ! -d "${SITE_DIR}/wp-includes" ]]; then
		rm -rf "${SITE_DIR}"
		mkdir -p "$(dirname "${SITE_DIR}")"
		cp -a "${GOLDEN_SITE_DIR}" "${SITE_DIR}"
	else
		rm -rf "${SITE_DIR}/wp-content" "${SITE_DIR}/wp-config.php" "${SITE_DIR}/.htaccess" "${SITE_DIR}/wp-cli.yml"
		cp -a "${GOLDEN_SITE_DIR}/wp-content" "${SITE_DIR}/wp-content"
		cp -a "${GOLDEN_SITE_DIR}/wp-config.php" "${SITE_DIR}/wp-config.php"
		if [[ -f "${GOLDEN_SITE_DIR}/wp-cli.yml" ]]; then
			cp -a "${GOLDEN_SITE_DIR}/wp-cli.yml" "${SITE_DIR}/wp-cli.yml"
		fi
		if [[ -f "${GOLDEN_SITE_DIR}/.htaccess" ]]; then
			cp -a "${GOLDEN_SITE_DIR}/.htaccess" "${SITE_DIR}/.htaccess"
		fi
	fi

	# Fresh per-iteration output & isolated runtime/socket directories.
	rm -rf "${OUTPUT_DIR}" "${iter_runtime_dir}"
	mkdir -p "${OUTPUT_DIR}" "${iter_runtime_dir}" "${BENCH_CACHE_DIR}"
}
