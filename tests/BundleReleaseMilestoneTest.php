<?php

use WP_CLI\Maintenance\Bundle;
use WP_CLI\Maintenance\Tests\GitHub_TestCase;

class BundleReleaseMilestoneTest extends GitHub_TestCase {

	const REPO = 'wp-cli/block-command';

	/**
	 * @param string[] $titles Open milestone titles.
	 */
	private function open_milestones( array $titles ) {
		$this->respond(
			'GET',
			'repos/' . self::REPO . '/milestones',
			array_map(
				function ( $title ) {
					return $this->fixture_object( 'milestone', null, [ 'title' => $title ] );
				},
				$titles
			)
		);
	}

	public function test_without_a_release_it_picks_the_lowest_version(): void {
		$this->open_milestones( [ '3.0.0', '2.9.0', '2.10.0' ] );

		$this->assertSame( '2.9.0', Bundle::get_release_milestone( self::REPO )->title );
	}

	public function test_without_a_release_it_ignores_titles_that_are_not_versions(): void {
		$this->open_milestones( [ '3.0.0', 'Backlog', 'Future' ] );

		$this->assertSame( '3.0.0', Bundle::get_release_milestone( self::REPO )->title );
	}

	public function test_without_a_release_it_compares_titles_without_the_v(): void {
		$this->open_milestones( [ 'v3.0.0', '2.9.0' ] );

		$this->assertSame( '2.9.0', Bundle::get_release_milestone( self::REPO )->title );
	}

	public function test_without_a_release_it_keeps_the_original_title(): void {
		$this->open_milestones( [ 'v3.0.0', 'v3.1.0' ] );

		$this->assertSame( 'v3.0.0', Bundle::get_release_milestone( self::REPO )->title );
	}

	public function test_without_a_release_it_returns_null_when_no_milestone_is_a_version(): void {
		$this->open_milestones( [ 'Backlog' ] );
		$this->assertNull( Bundle::get_release_milestone( self::REPO ) );

		$this->open_milestones( [] );
		$this->assertNull( Bundle::get_release_milestone( self::REPO ) );
	}
}
