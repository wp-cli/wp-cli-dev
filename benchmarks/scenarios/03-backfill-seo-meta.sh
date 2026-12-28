#!/usr/bin/env bash
# Scenario 03: Backfill missing _seo_reviewed post meta on published engineering posts.

SCENARIO_NAME="03-backfill-seo-meta"
SCENARIO_DESC="Backfill missing SEO meta on engineering posts"

run_scenario() {
	local post_id
	for post_id in $(wp post list --post_type=post --post_status=publish --category_name=engineering --format=ids); do
		if ! wp post meta get "${post_id}" _seo_reviewed >/dev/null 2>&1; then
			wp post meta update "${post_id}" _seo_reviewed pending >/dev/null
		fi
	done
}

verify_scenario() {
	local done_count pending_count
	done_count="$(db_query "SELECT COUNT(*) FROM wp_postmeta WHERE meta_key='_seo_reviewed' AND meta_value='done'")"
	assert_eq "5" "${done_count}" "Expected 5 existing _seo_reviewed=done rows preserved"

	pending_count="$(db_query "SELECT COUNT(*) FROM wp_postmeta WHERE meta_key='_seo_reviewed' AND meta_value='pending'")"
	assert_eq "10" "${pending_count}" "Expected 10 newly backfilled _seo_reviewed=pending rows"
}
