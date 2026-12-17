<?php
/**
 * Deterministic WordPress fixture seeder for WP-CLI performance benchmarks.
 *
 * Run via: wp eval-file benchmarks/lib/build-fixture.php
 */

if ( ! defined( 'ABSPATH' ) ) {
	fwrite( STDERR, "Must be run within WordPress via wp eval-file.\n" );
	exit( 1 );
}

global $wpdb;

// Write ownership marker first so even an interrupted seed remains safely resettable.
update_option( '_wp_cli_bench_fixture', '1', 'no' );

// 1. Create deterministic synthetic plugins in wp-content/plugins/.
$plugins_dir = WP_CONTENT_DIR . '/plugins';
$plugins     = [
	'acme-editorial/acme-editorial.php'       => <<<'PHP'
<?php
/**
 * Plugin Name: Acme Editorial Suite
 * Version: 1.4.0
 * Description: Custom post types, taxonomies, and editorial helpers.
 */
add_action( 'init', function () {
	register_post_type( 'case_study', [
		'label'  => 'Case Studies',
		'public' => true,
	] );
	register_taxonomy( 'topic', [ 'post', 'case_study' ], [
		'label'  => 'Topics',
		'public' => true,
	] );
} );
add_shortcode( 'acme_cta', function ( $atts ) {
	$a = shortcode_atts( [ 'label' => 'Learn more', 'url' => '#' ], $atts );
	return sprintf( '<a class="acme-cta" href="%s">%s</a>', esc_url( $a['url'] ), esc_html( $a['label'] ) );
} );
PHP
	,
	'acme-seo-helper/acme-seo-helper.php'     => <<<'PHP'
<?php
/**
 * Plugin Name: Acme SEO Helper
 * Version: 2.1.0
 * Description: Registers SEO audit post meta and canonical configuration.
 */
add_action( 'init', function () {
	register_post_meta( 'post', '_seo_reviewed', [
		'type'         => 'string',
		'single'       => true,
		'show_in_rest' => true,
	] );
	get_option( 'acme_seo_settings', [] );
} );
PHP
	,
	'legacy-crm-sync/legacy-crm-sync.php'     => <<<'PHP'
<?php
/**
 * Plugin Name: Legacy CRM Sync
 * Version: 0.9.3
 * Description: Legacy CRM connector scheduled for deprecation.
 */
add_action( 'init', function () {
	if ( ! has_action( 'legacy_crm_sync' ) ) {
		add_action( 'legacy_crm_sync', '__return_true' );
	}
} );
PHP
	,
	'legacy-xml-feed/legacy-xml-feed.php'     => <<<'PHP'
<?php
/**
 * Plugin Name: Legacy XML Feed
 * Version: 0.8.1
 * Description: Legacy partner XML feed generator.
 */
add_action( 'init', function () {
	add_filter( 'the_excerpt_rss', function ( $excerpt ) {
		return $excerpt;
	} );
} );
PHP
	,
	'draft-notes-widget/draft-notes-widget.php' => <<<'PHP'
<?php
/**
 * Plugin Name: Draft Notes Widget
 * Version: 1.0.2
 * Description: Editorial draft notes dashboard widget.
 */
PHP
	,
	'promo-banner-lite/promo-banner-lite.php' => <<<'PHP'
<?php
/**
 * Plugin Name: Promo Banner Lite
 * Version: 1.1.0
 * Description: Lightweight promotional banner.
 */
PHP
	,
];

foreach ( $plugins as $rel_path => $code ) {
	$full_path = $plugins_dir . '/' . $rel_path;
	$dir       = dirname( $full_path );
	if ( ! is_dir( $dir ) ) {
		mkdir( $dir, 0755, true );
	}
	file_put_contents( $full_path, $code );
}

// Activate 4 realistic plugins (2 active core-like + 2 legacy-* plugins).
$active_plugins = [
	'acme-editorial/acme-editorial.php',
	'acme-seo-helper/acme-seo-helper.php',
	'legacy-crm-sync/legacy-crm-sync.php',
	'legacy-xml-feed/legacy-xml-feed.php',
];
sort( $active_plugins );
update_option( 'active_plugins', $active_plugins );

// Switch to a deterministic bundled theme if available.
$preferred_themes = [ 'twentytwentyfive', 'twentytwentyfour', 'twentytwentythree' ];
foreach ( $preferred_themes as $theme_slug ) {
	if ( wp_get_theme( $theme_slug )->exists() ) {
		switch_theme( $theme_slug );
		break;
	}
}

// Configure permalinks so rewrite rules are realistic.
update_option( 'permalink_structure', '/%year%/%monthnum%/%postname%/' );
flush_rewrite_rules( true );

// 2. Role adjustments for deterministic security audit scenario (Scenario 10).
$contributor_role = get_role( 'contributor' );
if ( $contributor_role ) {
	$contributor_role->add_cap( 'upload_files' );
}
$editor_role = get_role( 'editor' );
if ( $editor_role ) {
	$editor_role->remove_cap( 'manage_editorial_workflow' );
}

// 3. Create users across roles.
$author_ids = [];
$roles_spec = [
	'editor'      => 3,
	'author'      => 10,
	'contributor' => 5,
	'subscriber'  => 6,
];

foreach ( $roles_spec as $role => $count ) {
	for ( $i = 1; $i <= $count; $i++ ) {
		$login = sprintf( '%s_%02d', $role, $i );
		$uid   = wp_insert_user(
			[
				'user_login'   => $login,
				'user_pass'    => 'BenchPass!123',
				'user_email'   => "{$login}@example.com",
				'display_name' => ucfirst( $role ) . " {$i}",
				'role'         => $role,
			]
		);
		if ( is_wp_error( $uid ) ) {
			fwrite( STDERR, "Failed creating user {$login}: " . $uid->get_error_message() . "\n" );
			exit( 1 );
		}
		update_user_meta( $uid, 'department', 0 === $i % 2 ? 'editorial' : 'engineering' );
		if ( 'author' === $role ) {
			$author_ids[] = $uid;
		}
	}
}

// 4. Create categories & tags.
$categories = [
	'engineering' => 'Engineering',
	'product'     => 'Product',
	'company'     => 'Company',
	'legacy-news' => 'Legacy News',
	'archive'     => 'Archive',
	'tutorials'   => 'Tutorials',
	'empty-cat'   => 'Empty Category',
];
$cat_ids    = [];
foreach ( $categories as $slug => $name ) {
	$term = wp_insert_term( $name, 'category', [ 'slug' => $slug ] );
	if ( is_wp_error( $term ) ) {
		$existing         = get_term_by( 'slug', $slug, 'category' );
		$cat_ids[ $slug ] = (int) $existing->term_id;
	} else {
		$cat_ids[ $slug ] = (int) $term['term_id'];
	}
}

$active_tag_slugs = [ 'php', 'wordpress', 'cli', 'performance', 'security', 'devops', 'mysql', 'release', 'guide', 'architecture' ];
$unused_tag_slugs = [ 'unused-tag-1', 'unused-tag-2', 'unused-tag-3', 'unused-tag-4', 'unused-tag-5' ];
$active_tag_ids   = [];

foreach ( array_merge( $active_tag_slugs, $unused_tag_slugs ) as $slug ) {
	$term = wp_insert_term( ucwords( str_replace( '-', ' ', $slug ) ), 'post_tag', [ 'slug' => $slug ] );
	if ( ! is_wp_error( $term ) && in_array( $slug, $active_tag_slugs, true ) ) {
		$active_tag_ids[] = (int) $term['term_id'];
	}
}

// Remove default "Hello world!" / sample page if present so counts are 100% deterministic.
foreach ( [ 1, 2, 3 ] as $default_id ) {
	if ( get_post( $default_id ) ) {
		wp_delete_post( $default_id, true );
	}
}

// Defer term counting during bulk seeding for faster fixture creation.
wp_defer_term_counting( true );
wp_defer_comment_counting( true );

// 5. Create 150 published posts.
$published_ids   = [];
$general_cats    = [ 'product', 'company', 'tutorials' ];
$base_timestamp  = strtotime( '2025-01-01 10:00:00 UTC' );

for ( $i = 1; $i <= 150; $i++ ) {
	$author_id = $author_ids[ ( $i - 1 ) % count( $author_ids ) ];
	$date_str  = gmdate( 'Y-m-d H:i:s', $base_timestamp + ( $i * 86400 ) );

	if ( $i <= 15 ) {
		$cat_slug = 'engineering';
	} elseif ( $i <= 25 ) {
		$cat_slug = 'legacy-news';
	} else {
		$cat_slug = $general_cats[ ( $i - 1 ) % count( $general_cats ) ];
	}

	$has_staging_url = ( $i <= 60 );
	$content         = sprintf(
		"<p>Article #%03d covering modern WordPress architecture and operations.</p>\n<p>See documentation at %s/docs/article-%03d and assets at %s/wp-content/uploads/img-%03d.png.</p>",
		$i,
		$has_staging_url ? 'http://staging.example.com' : 'https://www.example.com',
		$i,
		$has_staging_url ? 'http://staging.example.com' : 'https://www.example.com',
		$i
	);

	$pid = wp_insert_post(
		[
			'post_title'    => sprintf( 'Published Article %03d', $i ),
			'post_name'     => sprintf( 'published-article-%03d', $i ),
			'post_content'  => $content,
			'post_status'   => 'publish',
			'post_type'     => 'post',
			'post_author'   => $author_id,
			'post_date'     => $date_str,
			'post_date_gmt' => $date_str,
			'post_category' => [ $cat_ids[ $cat_slug ] ],
		],
		true
	);

	if ( is_wp_error( $pid ) ) {
		fwrite( STDERR, "Failed creating published post {$i}: " . $pid->get_error_message() . "\n" );
		exit( 1 );
	}

	$published_ids[] = $pid;

	// Assign 2 active tags to each published post.
	$t1 = $active_tag_ids[ ( $i - 1 ) % count( $active_tag_ids ) ];
	$t2 = $active_tag_ids[ ( $i + 2 ) % count( $active_tag_ids ) ];
	wp_set_post_terms( $pid, [ $t1, $t2 ], 'post_tag' );

	// For engineering posts (1..15): first 5 already have _seo_reviewed, next 10 do not.
	if ( $i <= 5 ) {
		update_post_meta( $pid, '_seo_reviewed', 'done' );
	}
	update_post_meta( $pid, '_editorial_batch', sprintf( 'batch-%02d', ( $i % 5 ) + 1 ) );

	if ( $has_staging_url ) {
		update_post_meta(
			$pid,
			'_cta_config',
			[
				'label'   => "Read Guide {$i}",
				'url'     => "http://staging.example.com/guides/article-{$i}",
				'img'     => "http://staging.example.com/wp-content/uploads/cta-{$i}.jpg",
				'enabled' => true,
			]
		);
	}
}

// 6. Create 19 regular draft posts (with strictly ascending dates) + 6 Release Note drafts.
$draft_start = strtotime( '2024-01-10 09:00:00 UTC' );
for ( $i = 1; $i <= 19; $i++ ) {
	$date_str = gmdate( 'Y-m-d H:i:s', $draft_start + ( ( $i - 1 ) * 30 * 86400 ) );
	$pid      = wp_insert_post(
		[
			'post_title'    => sprintf( 'Draft Post %02d', $i ),
			'post_name'     => sprintf( 'draft-post-%02d', $i ),
			'post_content'  => "<p>Work in progress draft #{$i}.</p>",
			'post_status'   => 'draft',
			'post_type'     => 'post',
			'post_author'   => $author_ids[ ( $i - 1 ) % count( $author_ids ) ],
			'post_date'     => $date_str,
			'post_date_gmt' => $date_str,
			'post_category' => [ $cat_ids['product'] ],
		],
		true
	);
	if ( is_wp_error( $pid ) ) {
		fwrite( STDERR, "Failed creating draft {$i}\n" );
		exit( 1 );
	}
	update_post_meta( $pid, '_draft_notes', "Notes for draft {$i}" );
}

$release_start = strtotime( '2026-01-01 12:00:00 UTC' );
for ( $i = 1; $i <= 6; $i++ ) {
	$date_str = gmdate( 'Y-m-d H:i:s', $release_start + ( ( $i - 1 ) * 15 * 86400 ) );
	wp_insert_post(
		[
			'post_title'    => sprintf( 'Release Note: v4.%d', $i ),
			'post_name'     => sprintf( 'release-note-v4-%d', $i ),
			'post_content'  => "<p>Changelog details for version 4.{$i}.</p>",
			'post_status'   => 'draft',
			'post_type'     => 'post',
			'post_author'   => $author_ids[0],
			'post_date'     => $date_str,
			'post_date_gmt' => $date_str,
			'post_category' => [ $cat_ids['company'] ],
		],
		true
	);
}

// 7. Create 15 pages (12 publish, 3 draft).
for ( $i = 1; $i <= 15; $i++ ) {
	wp_insert_post(
		[
			'post_title'   => sprintf( 'Site Page %02d', $i ),
			'post_name'    => sprintf( 'site-page-%02d', $i ),
			'post_content' => "<p>Static page content {$i}.</p>",
			'post_status'  => $i <= 12 ? 'publish' : 'draft',
			'post_type'    => 'page',
			'post_author'  => 1,
		],
		true
	);
}

// 8. Create 40 post revisions (2 revisions on each of the first 20 published posts).
for ( $i = 0; $i < 20; $i++ ) {
	$parent_id = $published_ids[ $i ];
	for ( $r = 1; $r <= 2; $r++ ) {
		$wpdb->insert(
			$wpdb->posts,
			[
				'post_author'           => $author_ids[ $i % count( $author_ids ) ],
				'post_date'             => '2025-02-01 08:00:00',
				'post_date_gmt'         => '2025-02-01 08:00:00',
				'post_content'          => "<p>Historical revision {$r} of post {$parent_id}.</p>",
				'post_title'            => sprintf( 'Published Article %03d', $i + 1 ),
				'post_excerpt'          => '',
				'post_status'           => 'inherit',
				'comment_status'        => 'closed',
				'ping_status'           => 'closed',
				'post_name'             => "{$parent_id}-revision-v{$r}",
				'to_ping'               => '',
				'pinged'                => '',
				'post_modified'         => '2025-02-01 08:00:00',
				'post_modified_gmt'     => '2025-02-01 08:00:00',
				'post_content_filtered' => '',
				'post_parent'           => $parent_id,
				'guid'                  => "http://example.com/?p={$parent_id}-rev-{$r}",
				'post_type'             => 'revision',
			]
		);
	}
}

// 9. Create 80 comments (50 approved, 20 spam, 10 hold).
for ( $i = 1; $i <= 80; $i++ ) {
	$post_id = $published_ids[ ( $i - 1 ) % 40 ];
	if ( $i <= 50 ) {
		$approved = '1';
	} elseif ( $i <= 70 ) {
		$approved = 'spam';
	} else {
		$approved = '0';
	}
	wp_insert_comment(
		[
			'comment_post_ID'      => $post_id,
			'comment_author'       => "Commenter {$i}",
			'comment_author_email' => "commenter{$i}@example.com",
			'comment_content'      => "Feedback comment #{$i} on article.",
			'comment_approved'     => $approved,
		]
	);
}

wp_defer_term_counting( false );
wp_defer_comment_counting( false );

// 10. Create realistic options (including serialized staging URLs) and transients.
for ( $i = 1; $i <= 70; $i++ ) {
	$autoload = $i <= 30 ? 'yes' : 'no';
	update_option( sprintf( 'acme_feature_flag_%02d', $i ), $i % 2 === 0 ? 'enabled' : 'disabled', $autoload );
}

for ( $i = 1; $i <= 10; $i++ ) {
	update_option(
		sprintf( 'acme_endpoint_config_%02d', $i ),
		[
			'base_url' => "http://staging.example.com/api/v{$i}",
			'cdn_url'  => "http://staging.example.com/static/v{$i}",
			'retries'  => 3,
			'nested'   => [
				'webhook' => "http://staging.example.com/hooks/service-{$i}",
			],
		],
		'yes'
	);
}

update_option(
	'acme_seo_settings',
	[
		'canonical_base' => 'http://staging.example.com',
		'og_default_img' => 'http://staging.example.com/wp-content/uploads/og.png',
		'sitemap'        => true,
	],
	'yes'
);

// 25 expired transients and 15 active transients (+10 years so snapshot does not expire).
$now         = time();
$ten_years   = 315360000;
for ( $i = 1; $i <= 25; $i++ ) {
	$key = sprintf( 'bench_exp_%02d', $i );
	add_option( "_transient_timeout_{$key}", $now - 86400 - $i, '', 'no' );
	add_option( "_transient_{$key}", [ 'cached' => true, 'idx' => $i ], '', 'no' );
}
for ( $i = 1; $i <= 15; $i++ ) {
	$key = sprintf( 'bench_live_%02d', $i );
	add_option( "_transient_timeout_{$key}", $now + $ten_years + $i, '', 'no' );
	add_option( "_transient_{$key}", [ 'cached' => true, 'idx' => $i ], '', 'no' );
}

// 11. Schedule deterministic custom cron events (+10 years so snapshot stays future-dated).
$future = $now + $ten_years;
$legacy_hooks = [ 'legacy_crm_sync', 'legacy_feed_rebuild', 'legacy_analytics_rollup' ];
foreach ( $legacy_hooks as $idx => $hook ) {
	wp_schedule_event( $future + ( $idx * 60 ), 'hourly', $hook, [ 'batch' => 1 ] );
	wp_schedule_single_event( $future + 3600 + ( $idx * 60 ), $hook, [ 'batch' => 2 ] );
}
wp_schedule_event( $future + 600, 'daily', 'acme_daily_digest' );
wp_schedule_event( $future + 900, 'hourly', 'acme_cache_warmup' );

echo "Fixture seeded successfully.\n";
