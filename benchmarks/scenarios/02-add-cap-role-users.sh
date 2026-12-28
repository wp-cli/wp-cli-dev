#!/usr/bin/env bash
# Scenario 02: Grant a custom capability to every user of a specific role (author).

SCENARIO_NAME="02-add-cap-role-users"
SCENARIO_DESC="Add custom capability to all author-role users"

run_scenario() {
	wp user list --role=author --field=ID \
		| xargs -r -I{} wp user add-cap {} manage_editorial_calendar >/dev/null
}

verify_scenario() {
	local author_caps non_author_caps
	author_caps="$(db_query "SELECT COUNT(*) FROM wp_usermeta um JOIN wp_users u ON u.ID = um.user_id WHERE u.user_login LIKE 'author_%' AND um.meta_key='wp_capabilities' AND um.meta_value LIKE '%\"manage_editorial_calendar\";b:1%'")"
	assert_eq "10" "${author_caps}" "Expected all 10 authors to have manage_editorial_calendar"

	non_author_caps="$(db_query "SELECT COUNT(*) FROM wp_usermeta um JOIN wp_users u ON u.ID = um.user_id WHERE u.user_login NOT LIKE 'author_%' AND um.meta_key='wp_capabilities' AND um.meta_value LIKE '%\"manage_editorial_calendar\";b:1%'")"
	assert_eq "0" "${non_author_caps}" "Expected no non-authors to receive manage_editorial_calendar"
}
