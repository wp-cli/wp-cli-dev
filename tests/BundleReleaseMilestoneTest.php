<?php

use WP_CLI\Maintenance\Bundle;
use WP_CLI\Maintenance\Tests\GitHub_TestCase;

/**
 * Tests for Bundle::get_release_milestone() when no release is given.
 */
class BundleReleaseMilestoneTest extends GitHub_TestCase {

	const REPO = 'repos/wp-cli/wp-cli-bundle';

	/**
	 * Registers the open milestones of the bundle repository.
	 *
	 * @param string[] $titles Milestone titles.
	 */
	private function open_milestones( array $titles ): void {
		$this->respond(
			'GET',
			self::REPO . '/milestones',
			array_map(
				static function ( $title ) {
					return [ 'title' => $title ];
				},
				$titles
			)
		);
	}

	public function test_picks_lowest_version_and_ignores_non_version_titles(): void {
		$this->open_milestones( [ '3.0.0', 'Backlog' ] );

		$milestone = Bundle::get_release_milestone( 'wp-cli/wp-cli-bundle' );

		$this->assertSame( '3.0.0', $milestone->title );
	}

	public function test_ignores_v_prefix_when_comparing_versions(): void {
		$this->open_milestones( [ 'v3.0.0', '2.9.0' ] );

		$milestone = Bundle::get_release_milestone( 'wp-cli/wp-cli-bundle' );

		$this->assertSame( '2.9.0', $milestone->title );
	}

	public function test_returns_original_title_of_the_lowest_version(): void {
		$this->open_milestones( [ 'v3.1.0', 'v3.0.0' ] );

		$milestone = Bundle::get_release_milestone( 'wp-cli/wp-cli-bundle' );

		$this->assertSame( 'v3.0.0', $milestone->title );
	}

	public function test_returns_null_when_no_open_milestone_is_a_version(): void {
		$this->open_milestones( [ 'Backlog', 'Future' ] );

		$this->assertNull( Bundle::get_release_milestone( 'wp-cli/wp-cli-bundle' ) );
	}

	public function test_explicit_release_still_matches_a_prefixed_title(): void {
		$this->respond(
			'GET',
			self::REPO . '/milestones?state=all',
			[
				[ 'title' => '2.9.0' ],
				[ 'title' => 'v3.0.0' ],
			]
		);

		$milestone = Bundle::get_release_milestone( 'wp-cli/wp-cli-bundle', '3.0.0' );

		$this->assertSame( 'v3.0.0', $milestone->title );
	}
}
