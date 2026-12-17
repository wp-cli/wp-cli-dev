#!/usr/bin/env bash
# Scenario 04: Migrate staging URLs to production across tables + flush caches & rewrites.

SCENARIO_NAME="04-staging-to-prod-search-replace"
SCENARIO_DESC="Search-replace staging URLs to prod + flush cache/rewrites"

run_scenario() {
	wp search-replace 'http://staging.example.com' 'https://www.example.com' \
		--all-tables-with-prefix --skip-columns=guid --report-changed-only >/dev/null
	wp cache flush >/dev/null
	wp rewrite flush >/dev/null
}

verify_scenario() {
	local leftover_posts leftover_meta leftover_opts prod_posts valid_serialized
	leftover_posts="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_content LIKE '%http://staging.example.com%'")"
	assert_eq "0" "${leftover_posts}" "Expected 0 staging URLs left in wp_posts"

	leftover_meta="$(db_query "SELECT COUNT(*) FROM wp_postmeta WHERE meta_value LIKE '%http://staging.example.com%'")"
	assert_eq "0" "${leftover_meta}" "Expected 0 staging URLs left in wp_postmeta"

	leftover_opts="$(db_query "SELECT COUNT(*) FROM wp_options WHERE option_value LIKE '%http://staging.example.com%'")"
	assert_eq "0" "${leftover_opts}" "Expected 0 staging URLs left in wp_options"

	prod_posts="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_type='post' AND post_status='publish' AND post_content LIKE '%https://www.example.com%'")"
	assert_eq "150" "${prod_posts}" "Expected all 150 published posts to reference https://www.example.com"

	valid_serialized="$(db_query "SELECT option_value FROM wp_options WHERE option_name='acme_seo_settings'" | php -r '$v = @unserialize(trim(stream_get_contents(STDIN))); echo (is_array($v) && ($v["canonical_base"] ?? "") === "https://www.example.com") ? "ok" : "bad";')"
	assert_eq "ok" "${valid_serialized}" "Expected serialized acme_seo_settings option to remain valid and updated"
}
