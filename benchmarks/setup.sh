#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

REBUILD_BUNDLE=0
REBUILD_FIXTURE=0
BUILD_PHAR=0
SYNC_WP_ENTRYPOINTS=0

for arg in "$@"; do
	case "$arg" in
		--rebuild-bundle) REBUILD_BUNDLE=1 ;;
		--rebuild-fixture) REBUILD_FIXTURE=1 ;;
		--build-phar) BUILD_PHAR=1 ;;
		--sync) SYNC_WP_ENTRYPOINTS=1 ;;
		--all) REBUILD_BUNDLE=1; REBUILD_FIXTURE=1 ;;
		*) echo "Unknown option: $arg" >&2; exit 1 ;;
	esac
done

sync_local_packages() {
	php -r '
		$repoRoot  = $argv[1];
		$vendorWp  = $argv[2];
		$composer  = json_decode(file_get_contents(dirname(dirname($vendorWp)) . "/composer.json"), true);
		$pkgMap    = [];
		foreach ($composer["repositories"] ?? [] as $repo) {
			if (($repo["type"] ?? "") !== "path" || empty($repo["url"])) continue;
			$pkgJsonPath = $repo["url"] . "/composer.json";
			if (!is_file($pkgJsonPath)) continue;
			$pkg = json_decode(file_get_contents($pkgJsonPath), true);
			if (!empty($pkg["name"]) && str_starts_with($pkg["name"], "wp-cli/")) {
				$pkgMap[substr($pkg["name"], 7)] = $repo["url"];
			}
		}

		function mirrorDir(string $src, string $dst, int $depth = 0): void {
			if (is_link($dst)) {
				unlink($dst);
			}
			if (!is_dir($dst)) {
				mkdir($dst, 0755, true);
			}
			$seen = [];
			foreach (scandir($src) as $entry) {
				if ($entry === "." || $entry === ".." || $entry === ".git") continue;
				if ($depth === 0 && ($entry === "vendor" || $entry === "features" || $entry === "tests")) continue;
				$seen[$entry] = true;
				$s = $src . "/" . $entry;
				$d = $dst . "/" . $entry;
				if (is_dir($s)) {
					mirrorDir($s, $d, $depth + 1);
				} elseif (is_file($s)) {
					if (is_link($d)) unlink($d);
					if (!is_file($d) || filemtime($s) !== filemtime($d) || filesize($s) !== filesize($d)) {
						copy($s, $d);
						$perm = is_executable($s) ? 0755 : 0644;
						chmod($d, $perm);
						touch($d, filemtime($s));
					}
				}
			}
			foreach (scandir($dst) as $entry) {
				if ($entry === "." || $entry === ".." || isset($seen[$entry])) continue;
				$d = $dst . "/" . $entry;
				if (is_dir($d) && !is_link($d)) {
					$it = new RecursiveIteratorIterator(
						new RecursiveDirectoryIterator($d, FilesystemIterator::SKIP_DOTS),
						RecursiveIteratorIterator::CHILD_FIRST
					);
					foreach ($it as $f) {
						$f->isDir() && !$f->isLink() ? rmdir($f->getPathname()) : unlink($f->getPathname());
					}
					rmdir($d);
				} else {
					unlink($d);
				}
			}
		}

		foreach ($pkgMap as $shortName => $srcDir) {
			$dstDir = $vendorWp . "/" . $shortName;
			if (!file_exists($dstDir) && !is_link($dstDir)) continue;
			mirrorDir($srcDir, $dstDir, 0);
		}
	' "${REPO_ROOT}" "${BUNDLE_DIR}/vendor/wp-cli"
}

mkdir -p "${RUNTIME_DIR}" "${BENCH_CACHE_DIR}"

# 1. Build a clean production-equivalent wp-cli-bundle Composer environment
#    pointing via path symlinks to the local wp-cli-dev packages.
if [[ ! -x "${BUNDLE_DIR}/vendor/bin/wp" || "${REBUILD_BUNDLE}" -eq 1 ]]; then
	echo "==> Setting up clean WP-CLI bundle in ${BUNDLE_DIR}..."
	rm -rf "${BUNDLE_DIR}"
	mkdir -p "${BUNDLE_DIR}"

	php -r '
		$repoRoot   = $argv[1];
		$bundleJson = json_decode(file_get_contents($repoRoot . "/wp-cli-bundle/composer.json"), true);
		$localRepos = [
			"wp-cli",
			"ability-command",
			"ai-command",
			"block-command",
			"cache-command",
			"checksum-command",
			"config-command",
			"core-command",
			"cron-command",
			"db-command",
			"embed-command",
			"entity-command",
			"eval-command",
			"export-command",
			"extension-command",
			"i18n-command",
			"import-command",
			"language-command",
			"maintenance-mode-command",
			"media-command",
			"package-command",
			"rewrite-command",
			"role-command",
			"scaffold-command",
			"search-replace-command",
			"server-command",
			"shell-command",
			"site-health-command",
			"super-admin-command",
			"widget-command",
			"php-cli-tools",
			"spyc",
			"wp-config-transformer",
			"mustache.php",
			"process",
			"sql-transform",
		];

		$repositories = [];
		$require      = [ "php" => ">=7.2.24" ];

		foreach ($localRepos as $dir) {
			$full = $repoRoot . "/" . $dir;
			if (!is_dir($full) || !file_exists($full . "/composer.json")) {
				continue;
			}
			$repositories[] = [
				"type"    => "path",
				"url"     => $full,
				"options" => [ "symlink" => true ],
			];
			$pkg = json_decode(file_get_contents($full . "/composer.json"), true);
			if (!empty($pkg["name"])) {
				if ($pkg["name"] === "wp-cli/mustangostang-spyc") {
					$require[$pkg["name"]] = "dev-master as 0.6.x-dev";
				} elseif ($pkg["name"] === "wp-cli/php-cli-tools") {
					$require[$pkg["name"]] = "dev-main as 0.13.x-dev";
				} elseif ($pkg["name"] === "wp-cli/wp-config-transformer") {
					$require[$pkg["name"]] = "dev-main as 1.2.x-dev";
				} elseif (isset($bundleJson["require"][$pkg["name"]]) || $pkg["name"] === "wp-cli/package-command") {
					$require[$pkg["name"]] = "dev-main";
				}
			}
		}

		$out = [
			"name"              => "wp-cli/benchmark-bundle",
			"description"       => "Clean production-equivalent WP-CLI bundle for benchmarking",
			"repositories"      => $repositories,
			"require"           => $require,
			"minimum-stability" => "dev",
			"prefer-stable"     => true,
			"config"            => [
				"optimize-autoloader" => true,
				"sort-packages"       => true,
			],
		];

		file_put_contents($argv[2], json_encode($out, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES) . "\n");
	' "${REPO_ROOT}" "${BUNDLE_DIR}/composer.json"

	composer --working-dir="${BUNDLE_DIR}" install --no-dev --no-interaction --optimize-autoloader
	sync_local_packages
elif [[ "${SYNC_WP_ENTRYPOINTS}" -eq 1 ]]; then
	sync_local_packages
	composer --working-dir="${BUNDLE_DIR}" dump-autoload --no-dev --optimize --quiet
fi

if [[ "${BUILD_PHAR}" -eq 1 ]]; then
	echo "==> Building WP-CLI Phar from clean bundle..."
	PHAR_OUT="${RUNTIME_DIR}/wp-cli.phar"
	PHAR_STAGE="${RUNTIME_DIR}/phar-stage"
	rm -rf "${PHAR_OUT}" "${PHAR_STAGE}"
	mkdir -p "${PHAR_STAGE}"
	cp -r "${BUNDLE_DIR}/vendor" "${PHAR_STAGE}/vendor"
	cp "${BUNDLE_DIR}/composer.json" "${BUNDLE_DIR}/composer.lock" "${PHAR_STAGE}/"
	mkdir -p "${PHAR_STAGE}/php" "${PHAR_STAGE}/utils"
	cp "${REPO_ROOT}/wp-cli-bundle/php/boot-phar.php" "${PHAR_STAGE}/php/boot-phar.php"
	cp "${REPO_ROOT}/wp-cli-bundle/utils/make-phar.php" "${PHAR_STAGE}/utils/"
	cp "${REPO_ROOT}/wp-cli-bundle/utils/make-phar-spec.php" "${PHAR_STAGE}/utils/"
	cp "${REPO_ROOT}/wp-cli-bundle/utils/amp-paths.txt" "${PHAR_STAGE}/utils/"
	chmod -R a+rX "${PHAR_STAGE}"
	(umask 0022 && php -dphar.readonly=0 -dauto_prepend_file="${REPO_ROOT}/vendor/autoload.php" "${PHAR_STAGE}/utils/make-phar.php" "${PHAR_OUT}" --quiet)
	rm -rf "${PHAR_STAGE}"
	echo "Built Phar: ${PHAR_OUT}"
fi

# 2. Build golden WordPress site + fixture SQL snapshot.
if [[ ! -f "${GOLDEN_SQL}" || ! -d "${GOLDEN_SITE_DIR}/wp-includes" || "${REBUILD_FIXTURE}" -eq 1 ]]; then
	echo "==> Building golden WordPress fixture..."
	rm -rf "${GOLDEN_SITE_DIR}" "${WORK_DIR}"
	mkdir -p "${GOLDEN_SITE_DIR}"

	cp -a "${REPO_ROOT}/wordpress-core/." "${GOLDEN_SITE_DIR}/"
	# Prevent WP-CLI from walking up into the parent wp-cli-dev/wp-cli.yml.
	printf '# Isolated benchmark WordPress site config\n' > "${GOLDEN_SITE_DIR}/wp-cli.yml"

	assert_safe_bench_db
	mysql_cmd -e "DROP DATABASE IF EXISTS \`${BENCH_DB_NAME}\`; CREATE DATABASE \`${BENCH_DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"

	WP_BIN="${BUNDLE_DIR}/vendor/bin/wp"
	(
		cd "${GOLDEN_SITE_DIR}"
		env WP_CLI_CACHE_DIR="${BENCH_CACHE_DIR}" \
			WP_CLI_PACKAGES_DIR="${RUNTIME_DIR}/empty-packages" \
			"${WP_BIN}" config create \
			--dbname="${BENCH_DB_NAME}" \
			--dbuser="${BENCH_DB_USER}" \
			--dbpass="${BENCH_DB_PASS}" \
			--dbhost="${BENCH_DB_HOST}" \
			--skip-check

		env WP_CLI_CACHE_DIR="${BENCH_CACHE_DIR}" \
			WP_CLI_PACKAGES_DIR="${RUNTIME_DIR}/empty-packages" \
			"${WP_BIN}" core install \
			--url="http://example.com" \
			--title="Acme Engineering Blog" \
			--admin_user="admin" \
			--admin_password="AdminPassword!123" \
			--admin_email="admin@example.com" \
			--skip-email

		env WP_CLI_CACHE_DIR="${BENCH_CACHE_DIR}" \
			WP_CLI_PACKAGES_DIR="${RUNTIME_DIR}/empty-packages" \
			"${WP_BIN}" eval-file "${BENCH_ROOT}/lib/build-fixture.php"
	)

	echo "==> Exporting golden database snapshot to ${GOLDEN_SQL}..."
	mysqldump_args=(-u "${BENCH_DB_USER}" -h "${BENCH_DB_HOST}" --no-tablespaces --single-transaction --routines --triggers)
	if [[ -n "${BENCH_DB_PASS}" ]]; then
		mysqldump_args+=(-p"${BENCH_DB_PASS}")
	fi
	mysqldump "${mysqldump_args[@]}" "${BENCH_DB_NAME}" > "${GOLDEN_SQL}"
	echo "==> Golden fixture ready."
fi

echo "==> Benchmark environment ready."
