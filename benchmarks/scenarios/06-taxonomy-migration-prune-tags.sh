#!/usr/bin/env bash
# Scenario 06: Reassign posts from deprecated category to archive and prune unused tags.

SCENARIO_NAME="06-taxonomy-migration-prune-tags"
SCENARIO_DESC="Reassign legacy-news posts to archive and prune unused tags"

run_scenario() {
	local post_id
	for post_id in $(wp post list --post_type=post --category_name=legacy-news --format=ids); do
		wp post term add "${post_id}" category archive >/dev/null
		wp post term remove "${post_id}" category legacy-news >/dev/null
	done

	wp term list post_tag --fields=term_id,count --format=csv \
		| awk -F, 'NR>1 && $2==0 {print $1}' \
		| xargs -r wp term delete post_tag >/dev/null
}

verify_scenario() {
	local legacy_count archive_count remaining_tags unused_left
	legacy_count="$(db_query "SELECT COUNT(*) FROM wp_term_relationships tr JOIN wp_term_taxonomy tt ON tt.term_taxonomy_id = tr.term_taxonomy_id JOIN wp_terms t ON t.term_id = tt.term_id WHERE tt.taxonomy='category' AND t.slug='legacy-news'")"
	assert_eq "0" "${legacy_count}" "Expected 0 posts left in legacy-news category"

	archive_count="$(db_query "SELECT COUNT(*) FROM wp_term_relationships tr JOIN wp_term_taxonomy tt ON tt.term_taxonomy_id = tr.term_taxonomy_id JOIN wp_terms t ON t.term_id = tt.term_id WHERE tt.taxonomy='category' AND t.slug='archive'")"
	assert_eq "10" "${archive_count}" "Expected 10 posts reassigned to archive category"

	remaining_tags="$(db_query "SELECT COUNT(*) FROM wp_term_taxonomy WHERE taxonomy='post_tag'")"
	assert_eq "10" "${remaining_tags}" "Expected 10 active post_tag terms remaining"

	unused_left="$(db_query "SELECT COUNT(*) FROM wp_terms t JOIN wp_term_taxonomy tt ON tt.term_id = t.term_id WHERE tt.taxonomy='post_tag' AND t.slug LIKE 'unused-tag-%'")"
	assert_eq "0" "${unused_left}" "Expected all unused tags deleted"
}
