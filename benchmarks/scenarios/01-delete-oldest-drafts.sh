#!/usr/bin/env bash
# Scenario 01: Delete the 5 least recent draft posts.

SCENARIO_NAME="01-delete-oldest-drafts"
SCENARIO_DESC="Delete the 5 least recent draft posts"

run_scenario() {
	wp post list --post_type=post --post_status=draft --fields=ID,post_date --format=csv \
		| tail -n +2 | sort -t, -k2,2 | head -n 5 | cut -d, -f1 \
		| xargs -r wp post delete --force >/dev/null
}

verify_scenario() {
	local remaining_drafts oldest_gone sixth_exists
	remaining_drafts="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_type='post' AND post_status='draft'")"
	assert_eq "20" "${remaining_drafts}" "Expected 20 remaining draft posts"

	oldest_gone="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_title IN ('Draft Post 01','Draft Post 02','Draft Post 03','Draft Post 04','Draft Post 05')")"
	assert_eq "0" "${oldest_gone}" "Expected oldest 5 drafts to be permanently deleted"

	sixth_exists="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_title='Draft Post 06' AND post_status='draft'")"
	assert_eq "1" "${sixth_exists}" "Expected Draft Post 06 to remain"
}
