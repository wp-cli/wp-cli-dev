#!/usr/bin/env bash
# Scenario 10: Security hardening — update role capabilities, deactivate legacy-* plugins, and verify.

SCENARIO_NAME="10-security-hardening-audit"
SCENARIO_DESC="Harden role caps, deactivate legacy-* plugins, verify active state"

run_scenario() {
	local plugins_report="${OUTPUT_DIR}/active-plugins.txt"
	wp cap add editor manage_editorial_workflow >/dev/null
	wp cap remove contributor upload_files >/dev/null
	wp plugin list --status=active --field=name \
		| grep '^legacy-' \
		| xargs -r wp plugin deactivate >/dev/null
	wp cap list editor | grep -Fxq manage_editorial_workflow
	wp plugin list --status=active --fields=name,status,version --format=json | jq -r '.[].name' | sort > "${plugins_report}"
}

verify_scenario() {
	local plugins_report="${OUTPUT_DIR}/active-plugins.txt"
	local active_list roles_check db_plugins
	active_list="$(paste -sd, "${plugins_report}")"
	assert_eq "acme-editorial,acme-seo-helper" "${active_list}" "Expected only non-legacy plugins active"

	roles_check="$(db_query "SELECT option_value FROM wp_options WHERE option_name='wp_user_roles'" | php -r '$r = @unserialize(trim(stream_get_contents(STDIN))); $ed = !empty($r["editor"]["capabilities"]["manage_editorial_workflow"]); $co = !isset($r["contributor"]["capabilities"]["upload_files"]); echo ($ed && $co) ? "ok" : "bad";')"
	assert_eq "ok" "${roles_check}" "Expected editor/contributor role capabilities updated in DB"

	db_plugins="$(db_query "SELECT option_value FROM wp_options WHERE option_name='active_plugins'" | php -r '$p = @unserialize(trim(stream_get_contents(STDIN))); echo is_array($p) ? count($p) : -1;')"
	assert_eq "2" "${db_plugins}" "Expected 2 active plugins in DB"
}
