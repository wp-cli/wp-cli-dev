#!/usr/bin/env bash
# Scenario 09: Bulk-publish draft release notes, record timestamp option, and verify count via jq.

SCENARIO_NAME="09-publish-release-batch"
SCENARIO_DESC="Publish draft release notes, update release option, verify count"

run_scenario() {
	local count_file="${OUTPUT_DIR}/published-release-notes.txt"
	wp post list --post_type=post --post_status=draft --fields=ID,post_title --format=csv \
		| awk -F, 'NR>1 && $2 ~ /^"?Release Note:/ {print $1}' \
		| xargs -r -I{} wp post update {} --post_status=publish >/dev/null
	wp option update last_release_published_at "2026-12-17T00:00:00Z" >/dev/null
	wp post list --post_type=post --post_status=publish --fields=ID,post_title --format=json \
		| jq '[.[] | select(.post_title | startswith("Release Note:"))] | length' > "${count_file}"
}

verify_scenario() {
	local count_file="${OUTPUT_DIR}/published-release-notes.txt"
	local reported pub_count draft_count opt_val
	reported="$(tr -d '[:space:]' < "${count_file}")"
	assert_eq "6" "${reported}" "Expected 6 published release notes in report"

	pub_count="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_type='post' AND post_status='publish'")"
	assert_eq "156" "${pub_count}" "Expected 156 total published posts"

	draft_count="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_type='post' AND post_status='draft'")"
	assert_eq "19" "${draft_count}" "Expected 19 remaining draft posts"

	opt_val="$(db_query "SELECT option_value FROM wp_options WHERE option_name='last_release_published_at'")"
	assert_eq "2026-12-17T00:00:00Z" "${opt_val}" "Expected last_release_published_at option updated"
}
