#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

RUNS=3
WARMUP=0
FILTER=""
LABEL=""
COMPARE_FILE=""
USE_PHAR=0
COLD_CACHE=0

for arg in "$@"; do
	case "$arg" in
		--runs=*) RUNS="${arg#*=}" ;;
		--warmup=*) WARMUP="${arg#*=}" ;;
		--scenario=*) FILTER="${arg#*=}" ;;
		--label=*) LABEL="${arg#*=}" ;;
		--compare=*) COMPARE_FILE="${arg#*=}" ;;
		--phar) USE_PHAR=1 ;;
		--cold-cache) COLD_CACHE=1 ;;
		--help|-h)
			cat <<'EOF'
Usage: benchmarks/run.sh [options]
  --runs=N           Number of measured iterations per scenario (default: 3)
  --warmup=N         Number of unmeasured warmup runs per scenario (default: 0)
  --scenario=SUBSTR  Only run scenarios matching substring
  --label=NAME       Save JSON results to benchmarks/.runtime/results/<NAME>.json
  --compare=FILE     Compare results against a previously saved JSON file
  --phar             Benchmark built Phar (benchmarks/.runtime/wp-cli.phar)
  --cold-cache       Clear WP_CLI_CACHE_DIR before every iteration
EOF
			exit 0
			;;
		*) echo "Unknown option: $arg" >&2; exit 1 ;;
	esac
done

if [[ ! -f "${GOLDEN_SQL}" || ! -x "${BUNDLE_DIR}/vendor/bin/wp" ]]; then
	echo "Fixture or bundle missing. Run benchmarks/setup.sh first." >&2
	exit 1
fi

WP_SHIM_DIR="${RUNTIME_DIR}/bin-shim"
rm -rf "${WP_SHIM_DIR}"
mkdir -p "${WP_SHIM_DIR}"

if [[ "${USE_PHAR}" -eq 1 ]]; then
	PHAR_PATH="${RUNTIME_DIR}/wp-cli.phar"
	if [[ ! -x "${PHAR_PATH}" ]]; then
		echo "Phar missing at ${PHAR_PATH}. Run benchmarks/setup.sh --build-phar first." >&2
		exit 1
	fi
	ln -s "${PHAR_PATH}" "${WP_SHIM_DIR}/wp"
	WP_TARGET_DESC="phar:${PHAR_PATH}"
else
	ln -s "${BUNDLE_DIR}/vendor/bin/wp" "${WP_SHIM_DIR}/wp"
	WP_TARGET_DESC="bundle:${BUNDLE_DIR}/vendor/bin/wp"
fi

RESULTS_DIR="${RUNTIME_DIR}/results"
mkdir -p "${RESULTS_DIR}"
RAW_CSV="${RESULTS_DIR}/latest-raw.csv"
echo "scenario,desc,iteration,ms" > "${RAW_CSV}"

echo "================================================================================"
echo "WP-CLI Benchmark Suite"
echo "Target: ${WP_TARGET_DESC} | Runs: ${RUNS} | Warmup: ${WARMUP} | Cold cache: ${COLD_CACHE}"
echo "================================================================================"

SCENARIO_FILES=()
for f in "${BENCH_ROOT}"/scenarios/*.sh; do
	if [[ -z "${FILTER}" || "$(basename "${f}")" == *"${FILTER}"* ]]; then
		SCENARIO_FILES+=("${f}")
	fi
done

if [[ ${#SCENARIO_FILES[@]} -eq 0 ]]; then
	echo "No scenarios matched filter '${FILTER}'." >&2
	exit 1
fi

ITER_RUNTIME_DIR="${WORK_DIR}/iter-runtime"
ITER_WORKER_DIR="/tmp/wpc-bench-$$"
trap 'cleanup_isolated_workers "${ITER_WORKER_DIR}"; rm -rf "${ITER_WORKER_DIR}"' EXIT

for scenario_file in "${SCENARIO_FILES[@]}"; do
	unset SCENARIO_NAME SCENARIO_DESC
	unset -f run_scenario verify_scenario 2>/dev/null || true
	# shellcheck disable=SC1090
	source "${scenario_file}"

	total_iters=$((WARMUP + RUNS))
	printf "%-36s " "${SCENARIO_NAME}"

	for (( iter = 1; iter <= total_iters; iter++ )); do
		cleanup_isolated_workers "${ITER_WORKER_DIR}"
		rm -rf "${ITER_WORKER_DIR}"
		reset_fixture_state "${ITER_RUNTIME_DIR}"
		if [[ "${COLD_CACHE}" -eq 1 ]]; then
			rm -rf "${BENCH_CACHE_DIR}"
			mkdir -p "${BENCH_CACHE_DIR}"
		fi

		iter_tmp="${ITER_RUNTIME_DIR}/tmp"
		iter_xdg="${ITER_RUNTIME_DIR}/xdg"
		mkdir -p "${iter_tmp}" "${iter_xdg}" "${ITER_WORKER_DIR}"

		t0="$(now_ns)"
		(
			cd "${SITE_DIR}"
			export PATH="${WP_SHIM_DIR}:${PATH}"
			export WP_CLI_CONFIG_PATH="/dev/null"
			export WP_CLI_CACHE_DIR="${BENCH_CACHE_DIR}"
			export WP_CLI_PACKAGES_DIR="${RUNTIME_DIR}/empty-packages"
			export WP_CLI_WORKER_DIR="${ITER_WORKER_DIR}"
			export XDG_RUNTIME_DIR="${iter_xdg}"
			export TMPDIR="${iter_tmp}"
			export OUTPUT_DIR="${OUTPUT_DIR}"
			run_scenario </dev/null
		)
		t1="$(now_ns)"

		# Clean up any worker processes started during the iteration BEFORE verifying
		# so nothing lingers between iterations or scenarios.
		cleanup_isolated_workers "${ITER_WORKER_DIR}"
		cleanup_isolated_workers "${ITER_RUNTIME_DIR}"

		# Always verify correctness (untimed).
		verify_scenario

		elapsed_ms="$(php -r 'printf("%.2f", ($argv[2] - $argv[1]) / 1e6);' "${t0}" "${t1}")"

		if (( iter > WARMUP )); then
			measured_idx=$((iter - WARMUP))
			echo "${SCENARIO_NAME},\"${SCENARIO_DESC}\",${measured_idx},${elapsed_ms}" >> "${RAW_CSV}"
			printf "%8.1fms" "${elapsed_ms}"
		else
			printf " (w:%6.1fms)" "${elapsed_ms}"
		fi
	done
	printf "  [PASS]\n"
done

JSON_OUT="${RESULTS_DIR}/latest.json"
if [[ -n "${LABEL}" ]]; then
	JSON_OUT="${RESULTS_DIR}/${LABEL}.json"
fi

php -r '
$csvFile     = $argv[1];
$jsonOut     = $argv[2];
$compareFile = $argv[3];
$targetDesc  = $argv[4];
$runs        = (int) $argv[5];
$coldCache   = (bool) $argv[6];

$rows = [];
$fh = fopen($csvFile, "r");
fgetcsv($fh); // header
while (($row = fgetcsv($fh)) !== false) {
	if (count($row) < 4) continue;
	[$name, $desc, $iter, $ms] = $row;
	if (!isset($rows[$name])) {
		$rows[$name] = ["name" => $name, "desc" => $desc, "samples_ms" => []];
	}
	$rows[$name]["samples_ms"][] = (float) $ms;
}
fclose($fh);

$scenarios = [];
$totalMeanSum = 0.0;
$totalMedianSum = 0.0;
foreach ($rows as $name => $info) {
	$s = $info["samples_ms"];
	sort($s);
	$n = count($s);
	$mean = array_sum($s) / $n;
	$median = ($n % 2 === 1) ? $s[(int)($n / 2)] : ($s[$n / 2 - 1] + $s[$n / 2]) / 2.0;
	$var = 0.0;
	foreach ($s as $v) { $var += ($v - $mean) ** 2; }
	$std = $n > 1 ? sqrt($var / ($n - 1)) : 0.0;

	$scenarios[$name] = [
		"name"       => $name,
		"desc"       => $info["desc"],
		"samples_ms" => $info["samples_ms"],
		"mean_ms"    => round($mean, 2),
		"median_ms"  => round($median, 2),
		"min_ms"     => round(min($s), 2),
		"max_ms"     => round(max($s), 2),
		"stddev_ms"  => round($std, 2),
	];
	$totalMeanSum += $mean;
	$totalMedianSum += $median;
}

$count = count($scenarios);
$avgMean = $count > 0 ? $totalMeanSum / $count : 0.0;
$avgMedian = $count > 0 ? $totalMedianSum / $count : 0.0;

$summary = [
	"timestamp"           => gmdate("c"),
	"target"              => $targetDesc,
	"runs_per_scenario"   => $runs,
	"cold_cache"          => $coldCache,
	"env"                 => [
		"WP_CLI_ENABLE_WORKER"  => getenv("WP_CLI_ENABLE_WORKER") ?: null,
		"WP_CLI_DISABLE_WORKER" => getenv("WP_CLI_DISABLE_WORKER") ?: null,
		"WP_CLI_DISABLE_OPCACHE"=> getenv("WP_CLI_DISABLE_OPCACHE") ?: null,
	],
	"scenario_count"      => $count,
	"total_mean_ms"       => round($totalMeanSum, 2),
	"avg_scenario_mean_ms"=> round($avgMean, 2),
	"total_median_ms"     => round($totalMedianSum, 2),
	"avg_scenario_median_ms" => round($avgMedian, 2),
	"scenarios"           => $scenarios,
];

file_put_contents($jsonOut, json_encode($summary, JSON_PRETTY_PRINT) . "\n");

echo "\nSummary (saved to {$jsonOut}):\n";
echo str_repeat("-", 80) . "\n";
printf("%-36s %10s %10s %10s %10s\n", "Scenario", "Mean(ms)", "Med(ms)", "Min(ms)", "Std(ms)");
echo str_repeat("-", 80) . "\n";
foreach ($scenarios as $sc) {
	printf("%-36s %10.1f %10.1f %10.1f %10.1f\n", $sc["name"], $sc["mean_ms"], $sc["median_ms"], $sc["min_ms"], $sc["stddev_ms"]);
}
echo str_repeat("-", 80) . "\n";
printf("%-36s %10.1f %10.1f\n", "TOTAL (sum across scenarios)", $totalMeanSum, $totalMedianSum);
printf("%-36s %10.1f %10.1f\n", "AVERAGE per scenario", $avgMean, $avgMedian);

if ($compareFile !== "" && is_file($compareFile)) {
	$base = json_decode(file_get_contents($compareFile), true);
	if (is_array($base) && isset($base["scenarios"])) {
		echo "\nComparison vs Baseline ({$compareFile}):\n";
		echo str_repeat("=", 96) . "\n";
		printf("%-36s %11s %11s %11s %10s %10s\n", "Scenario", "Base(ms)", "New(ms)", "Saved(ms)", "Faster(%)", "Speedup");
		echo str_repeat("-", 96) . "\n";
		$baseSum = 0.0;
		$newSum  = 0.0;
		$pcts    = [];
		foreach ($scenarios as $name => $sc) {
			if (!isset($base["scenarios"][$name])) continue;
			$b = (float) $base["scenarios"][$name]["mean_ms"];
			$n = (float) $sc["mean_ms"];
			$baseSum += $b;
			$newSum  += $n;
			$saved = $b - $n;
			$pct   = $b > 0 ? ($saved / $b) * 100.0 : 0.0;
			$sp    = $n > 0 ? ($b / $n) : 0.0;
			$pcts[] = $pct;
			printf("%-36s %11.1f %11.1f %11.1f %9.2f%% %9.2fx\n", $name, $b, $n, $saved, $pct, $sp);
		}
		echo str_repeat("-", 96) . "\n";
		$totalSaved = $baseSum - $newSum;
		$overallPct = $baseSum > 0 ? ($totalSaved / $baseSum) * 100.0 : 0.0;
		$overallSp  = $newSum > 0 ? ($baseSum / $newSum) : 0.0;
		$avgPct     = count($pcts) > 0 ? array_sum($pcts) / count($pcts) : 0.0;
		printf("%-36s %11.1f %11.1f %11.1f %9.2f%% %9.2fx\n", "OVERALL (wall-time avg/total)", $baseSum, $newSum, $totalSaved, $overallPct, $overallSp);
		printf("%-36s %47.2f%%\n", "MEAN of per-scenario % reductions", $avgPct);
		echo str_repeat("=", 96) . "\n";
	}
}
' "${RAW_CSV}" "${JSON_OUT}" "${COMPARE_FILE}" "${WP_TARGET_DESC}" "${RUNS}" "${COLD_CACHE}"
