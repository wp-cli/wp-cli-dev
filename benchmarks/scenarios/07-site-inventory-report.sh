#!/usr/bin/env bash
# Scenario 07: Generate a site health & inventory report across options, posts, users, plugins, and themes.

SCENARIO_NAME="07-site-inventory-report"
SCENARIO_DESC="Generate site inventory report (options, posts, users, plugins, theme)"

run_scenario() {
	local report_file="${OUTPUT_DIR}/site-inventory.txt"
	{
		echo "site_url=$(wp option get siteurl)"
		echo "blogname=$(wp option get blogname)"
		echo "wp_version=$(wp core version)"
		echo "published_posts=$(wp post list --post_type=post --post_status=publish --format=count)"
		echo "draft_posts=$(wp post list --post_type=post --post_status=draft --format=count)"
		echo "total_users=$(wp user list --format=count)"
		echo "active_plugins=$(wp plugin list --status=active --field=name | paste -sd, -)"
		echo "inactive_plugins=$(wp plugin list --status=inactive --field=name | paste -sd, -)"
		echo "active_theme=$(wp theme list --status=active --field=name)"
	} > "${report_file}"
}

verify_scenario() {
	local report_file="${OUTPUT_DIR}/site-inventory.txt"
	assert_file_contains "${report_file}" "site_url=http://example.com" "Report site_url"
	assert_file_contains "${report_file}" "blogname=Acme Engineering Blog" "Report blogname"
	assert_file_contains "${report_file}" "published_posts=150" "Report published_posts"
	assert_file_contains "${report_file}" "draft_posts=25" "Report draft_posts"
	assert_file_contains "${report_file}" "total_users=25" "Report total_users"
	assert_file_contains "${report_file}" "active_plugins=acme-editorial,acme-seo-helper,legacy-crm-sync,legacy-xml-feed" "Report active_plugins"
	assert_file_contains "${report_file}" "draft-notes-widget" "Report inactive_plugins"
	assert_file_contains "${report_file}" "active_theme=twentytwentyfive" "Report active_theme"
}
