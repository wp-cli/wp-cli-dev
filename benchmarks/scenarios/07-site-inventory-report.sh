#!/usr/bin/env bash
# Scenario 07: Generate a site health & inventory report across options, posts, users, plugins, and themes.

SCENARIO_NAME="07-site-inventory-report"
SCENARIO_DESC="Generate site inventory report (options, posts, users, plugins, theme)"

run_scenario() {
	local report_file="${OUTPUT_DIR}/site-inventory.txt"
	local site_url blogname wp_version published_posts draft_posts total_users active_plugins inactive_plugins active_theme

	site_url="$(wp option get siteurl)"
	blogname="$(wp option get blogname)"
	wp_version="$(wp core version)"
	published_posts="$(wp post list --post_type=post --post_status=publish --format=count)"
	draft_posts="$(wp post list --post_type=post --post_status=draft --format=count)"
	total_users="$(wp user list --format=count)"
	active_plugins="$(wp plugin list --status=active --field=name | paste -sd, -)"
	inactive_plugins="$(wp plugin list --status=inactive --field=name | paste -sd, -)"
	active_theme="$(wp theme list --status=active --field=name)"

	{
		printf 'site_url=%s\n' "${site_url}"
		printf 'blogname=%s\n' "${blogname}"
		printf 'wp_version=%s\n' "${wp_version}"
		printf 'published_posts=%s\n' "${published_posts}"
		printf 'draft_posts=%s\n' "${draft_posts}"
		printf 'total_users=%s\n' "${total_users}"
		printf 'active_plugins=%s\n' "${active_plugins}"
		printf 'inactive_plugins=%s\n' "${inactive_plugins}"
		printf 'active_theme=%s\n' "${active_theme}"
	} > "${report_file}"
}

verify_scenario() {
	local report_file="${OUTPUT_DIR}/site-inventory.txt"
	local expected_wp_ver
	expected_wp_ver="$(php -r 'require $argv[1]; echo $wp_version;' "${SITE_DIR}/wp-includes/version.php")"

	local expected_theme
	expected_theme="$(db_query "SELECT option_value FROM wp_options WHERE option_name = 'stylesheet';")"

	assert_file_contains "${report_file}" "site_url=http://example.com" "Report site_url"
	assert_file_contains "${report_file}" "blogname=Acme Engineering Blog" "Report blogname"
	assert_file_contains "${report_file}" "wp_version=${expected_wp_ver}" "Report wp_version"
	assert_file_contains "${report_file}" "published_posts=150" "Report published_posts"
	assert_file_contains "${report_file}" "draft_posts=25" "Report draft_posts"
	assert_file_contains "${report_file}" "total_users=25" "Report total_users"
	assert_file_contains "${report_file}" "active_plugins=acme-editorial,acme-seo-helper,legacy-crm-sync,legacy-xml-feed" "Report active_plugins"
	if ! grep -Eq '^inactive_plugins=.*draft-notes-widget' "${report_file}"; then
		echo "ASSERTION FAILED (Report inactive_plugins): missing draft-notes-widget on inactive_plugins line" >&2
		return 1
	fi
	assert_file_contains "${report_file}" "active_theme=${expected_theme}" "Report active_theme"
}
