<?php

use WP_CLI\ExitException;
use WP_CLI\Maintenance\Doctor_Command;
use WP_CLI\Maintenance\GitHub;
use WP_CLI\Maintenance\Tests\GitHub_TestCase;

class DoctorCommandTest extends GitHub_TestCase {

	/**
	 * Overrides the GitHub auth token used by the command under test.
	 *
	 * @param string $token
	 * @param string $source
	 */
	private function set_token( $token, $source = 'GH_TOKEN' ) {
		$property = new ReflectionProperty( GitHub::class, 'auth' );
		if ( PHP_VERSION_ID < 80100 ) {
			$property->setAccessible( true );
		}
		$property->setValue(
			null,
			[
				'token'  => $token,
				'source' => $source,
			]
		);
	}

	/**
	 * Runs `wp maintenance doctor --format=json` with the given token and user response headers.
	 *
	 * @param string                $token
	 * @param array<string, string> $user_headers
	 *
	 * @return array{exit_code: int, checks: array<string, array{status: string, message: string}>}
	 */
	private function run_doctor( $token, array $user_headers ) {
		$this->set_token( $token );
		$this->respond( 'GET', 'user', [ 'login' => 'octocat' ], 200, $user_headers );
		$this->respond(
			'GET',
			'rate_limit',
			[
				'resources' => [
					'core' => [
						'remaining' => 4500,
						'limit'     => 5000,
						'reset'     => 1797720000,
					],
				],
			]
		);

		$exit_code = 0;
		ob_start();
		try {
			( new Doctor_Command() )( [], [ 'format' => 'json' ] );
		} catch ( ExitException $exception ) {
			$exit_code = $exception->getCode();
		} finally {
			$output = (string) ob_get_clean();
		}

		$decoded = json_decode( $output, true );
		$this->assertIsArray( $decoded, "Expected JSON output, got: {$output}" );

		$checks = [];
		foreach ( $decoded as $row ) {
			$checks[ $row['check'] ] = [
				'status'  => $row['status'],
				'message' => $row['message'],
			];
		}

		return [
			'exit_code' => $exit_code,
			'checks'    => $checks,
		];
	}

	public function test_github_app_user_token_with_empty_oauth_scopes_header_passes(): void {
		$result = $this->run_doctor( 'ghu_exampletoken123', [ 'X-OAuth-Scopes' => '' ] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'does not report scopes', $result['checks']['scopes']['message'] );
	}

	public function test_github_app_user_token_with_whitespace_oauth_scopes_header_passes(): void {
		$result = $this->run_doctor( 'ghu_exampletoken123', [ 'X-OAuth-Scopes' => '   ' ] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'does not report scopes', $result['checks']['scopes']['message'] );
	}

	public function test_classic_pat_with_comma_only_oauth_scopes_header_fails(): void {
		$result = $this->run_doctor( 'ghp_exampletoken123', [ 'X-OAuth-Scopes' => ' , ' ] );

		$this->assertSame( 1, $result['exit_code'] );
		$this->assertSame( 'error', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'lacks the `repo` or `public_repo` scope', $result['checks']['scopes']['message'] );
	}

	public function test_fine_grained_pat_without_oauth_scopes_header_passes(): void {
		$result = $this->run_doctor( 'github_pat_exampletoken123', [] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'does not report scopes', $result['checks']['scopes']['message'] );
	}

	public function test_fine_grained_pat_with_empty_oauth_scopes_header_passes(): void {
		$result = $this->run_doctor( 'github_pat_exampletoken123', [ 'X-OAuth-Scopes' => '' ] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'does not report scopes', $result['checks']['scopes']['message'] );
	}

	public function test_classic_pat_with_empty_oauth_scopes_header_fails(): void {
		$result = $this->run_doctor( 'ghp_exampletoken123', [ 'X-OAuth-Scopes' => '' ] );

		$this->assertSame( 1, $result['exit_code'] );
		$this->assertSame( 'error', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'lacks the `repo` or `public_repo` scope', $result['checks']['scopes']['message'] );
	}

	public function test_classic_oauth_token_without_repo_scope_fails(): void {
		$result = $this->run_doctor( 'gho_exampletoken123', [ 'X-OAuth-Scopes' => 'read:user, gist' ] );

		$this->assertSame( 1, $result['exit_code'] );
		$this->assertSame( 'error', $result['checks']['scopes']['status'] );
		$this->assertStringContainsString( 'lacks the `repo` or `public_repo` scope', $result['checks']['scopes']['message'] );
	}

	public function test_classic_pat_with_repo_scope_passes(): void {
		$result = $this->run_doctor( 'ghp_exampletoken123', [ 'X-OAuth-Scopes' => 'repo, read:org' ] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertSame( 'Token scopes: repo, read:org.', $result['checks']['scopes']['message'] );
	}

	public function test_classic_pat_with_public_repo_scope_passes(): void {
		$result = $this->run_doctor( 'ghp_exampletoken123', [ 'X-OAuth-Scopes' => 'public_repo' ] );

		$this->assertSame( 0, $result['exit_code'] );
		$this->assertSame( 'ok', $result['checks']['scopes']['status'] );
		$this->assertSame( 'Token scopes: public_repo.', $result['checks']['scopes']['message'] );
	}
}
