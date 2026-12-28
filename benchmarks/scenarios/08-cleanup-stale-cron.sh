#!/usr/bin/env bash
# Scenario 08: Audit and remove stale legacy_* cron hooks, then list remaining hooks.

SCENARIO_NAME="08-cleanup-stale-cron"
SCENARIO_DESC="Delete stale legacy_* cron events and verify remaining schedule"

run_scenario() {
	local report_file="${OUTPUT_DIR}/remaining-cron-hooks.txt"
	wp cron event list --fields=hook,next_run_gmt --format=csv \
		| awk -F, 'NR>1 && $1 ~ /^legacy_/ {print $1}' \
		| sort -u \
		| xargs -r -n1 wp cron event delete >/dev/null
	wp cron event list --field=hook | sort -u > "${report_file}"
}

verify_scenario() {
	local report_file="${OUTPUT_DIR}/remaining-cron-hooks.txt"
	assert_file_not_contains "${report_file}" "legacy_crm_sync" "legacy_crm_sync should be deleted"
	assert_file_not_contains "${report_file}" "legacy_feed_rebuild" "legacy_feed_rebuild should be deleted"
	assert_file_not_contains "${report_file}" "legacy_analytics_rollup" "legacy_analytics_rollup should be deleted"
	assert_file_contains "${report_file}" "acme_daily_digest" "acme_daily_digest should remain"
	assert_file_contains "${report_file}" "acme_cache_warmup" "acme_cache_warmup should remain"

	local db_legacy
	db_legacy="$(db_query "SELECT option_value FROM wp_options WHERE option_name='cron'" | php -r '$c = @unserialize(trim(stream_get_contents(STDIN))); $n = 0; if (is_array($c)) { foreach ($c as $ts => $hooks) { if (is_array($hooks)) { foreach (array_keys($hooks) as $h) { if (str_starts_with($h, "legacy_")) $n++; } } } } echo $n;')"
	assert_eq "0" "${db_legacy}" "Expected 0 legacy_* hooks left in cron option"
}
