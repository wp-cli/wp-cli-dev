#!/usr/bin/env bash
# Scenario 05: Site hygiene cleanup (spam comments, revisions, expired transients).

SCENARIO_NAME="05-hygiene-cleanup"
SCENARIO_DESC="Purge spam comments, post revisions, and expired transients"

run_scenario() {
	wp comment list --status=spam --format=ids | xargs -r wp comment delete --force >/dev/null
	wp post list --post_type=revision --format=ids | xargs -r wp post delete --force >/dev/null
	wp transient delete --expired >/dev/null
}

verify_scenario() {
	local spam_left approved_left rev_left exp_trans live_trans
	spam_left="$(db_query "SELECT COUNT(*) FROM wp_comments WHERE comment_approved='spam'")"
	assert_eq "0" "${spam_left}" "Expected 0 spam comments remaining"

	approved_left="$(db_query "SELECT COUNT(*) FROM wp_comments WHERE comment_approved='1'")"
	assert_eq "50" "${approved_left}" "Expected 50 approved comments preserved"

	rev_left="$(db_query "SELECT COUNT(*) FROM wp_posts WHERE post_type='revision'")"
	assert_eq "0" "${rev_left}" "Expected 0 revisions remaining"

	exp_trans="$(db_query "SELECT COUNT(*) FROM wp_options WHERE option_name LIKE '_transient_bench_exp_%'")"
	assert_eq "0" "${exp_trans}" "Expected 0 expired transients remaining"

	live_trans="$(db_query "SELECT COUNT(*) FROM wp_options WHERE option_name LIKE '_transient_bench_live_%'")"
	assert_eq "15" "${live_trans}" "Expected 15 active transients preserved"
}
