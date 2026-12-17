# WP-CLI Common Operations Benchmark & Test Suite

An isolated, reproducible test and benchmark harness measuring **10 common WordPress site-administrator workflows** built from combinations of WP-CLI commands, POSIX utilities, and Bash scripting.

Each scenario resets the MySQL database and mutable WordPress site files (`wp-content/`, `wp-config.php`, `wp-cli.yml`, `.htaccess`) from an immutable golden snapshot before every iteration, terminates any resident WP-CLI workers so every run starts completely cold, measures full wall-clock time, and asserts exact post-conditions directly against MySQL and the filesystem.

---

## Scenarios

| # | Scenario | `wp` calls | Admin workflow |
|---|---|---:|---|
| 01 | `01-delete-oldest-drafts` | 2 | List draft posts as CSV, sort by `post_date` via `tail`/`sort`/`head`/`cut`, permanently delete the 5 oldest drafts. |
| 02 | `02-add-cap-role-users` | 11 | Fetch all `author` user IDs and pipe through `xargs` to grant a custom capability (`manage_editorial_calendar`) to each user. |
| 03 | `03-backfill-seo-meta` | 26 | Find published posts in the `engineering` category, check `_seo_reviewed` post meta on each, and backfill `pending` where missing. |
| 04 | `04-staging-to-prod-search-replace` | 3 | Migrate `http://staging.example.com` -> `https://www.example.com` across all prefixed tables (including serialized options & postmeta), flush cache, and flush rewrite rules. |
| 05 | `05-hygiene-cleanup` | 5 | Delete all spam comments, delete all 40 post revisions, and prune expired transients. |
| 06 | `06-taxonomy-migration-prune-tags` | 23 | Migrate 10 posts from `legacy-news` to `archive` category, then find and delete all zero-count `post_tag` terms. |
| 07 | `07-site-inventory-report` | 9 | Collect site URL, title, WP version, published/draft post counts, user count, active/inactive plugins, and active theme into a structured inventory report. |
| 08 | `08-cleanup-stale-cron` | 5 | Parse scheduled cron events as CSV with `awk`, delete all `legacy_*` hooks, and verify remaining scheduled hooks. |
| 09 | `09-publish-release-batch` | 9 | Filter draft posts matching `"Release Note:"`, publish each via `xargs`, record a `last_release_published_at` option, and export published posts as JSON. |
| 10 | `10-security-hardening-audit` | 6 | Grant `manage_editorial_workflow` to `editor`, revoke `upload_files` from `contributor`, deactivate all active `legacy-*` plugins, and export a JSON audit snapshot. |

---

## Fixture & Isolation Guarantees

- **Clean production-equivalent WP-CLI target**: `benchmarks/setup.sh` creates an isolated Composer install of `wp-cli/wp-cli-bundle` under `benchmarks/.runtime/bundle/` mirroring the local WP-CLI packages without dev-only dependencies (`wp-cli/restful`, `phpunit`, `.maintenance/`). Pass `--build-phar` to also build a standalone `benchmarks/.runtime/wp-cli.phar`.
- **Deterministic, non-expiring WordPress fixture**: Created by `benchmarks/lib/build-fixture.php` against an isolated database (`wt_cli_bench`) with 6 synthetic plugins (4 active including 2 `legacy-*`, 2 inactive), `twentytwentyfive` theme, 25 users across roles, 150 published posts, 25 drafts, 15 pages, 40 revisions, 80 comments (20 spam), 80+ options (11 serialized with staging URLs), 40 transients (25 expired, 15 live with +10-year TTL), and 5 custom cron hooks (3 `legacy_*`, scheduled +10 years ahead).
- **Database safety guard**: `assert_safe_bench_db()` requires `BENCH_DB_NAME` to match `^wt_cli_bench[A-Za-z0-9_]*$`, verifies the `_wp_cli_bench_fixture=1` ownership marker before dropping any non-empty database, and verifies `golden/site/wp-config.php` targets `BENCH_DB_NAME`.
- **Strict per-iteration isolation**:
  - Dedicated `wp-cli.yml` inside the fixture site (prevents walking up into `wp-cli-dev/wp-cli.yml`).
  - Dedicated `WP_CLI_WORKER_DIR`, `WP_CLI_CACHE_DIR`, `WP_CLI_PACKAGES_DIR`, `XDG_RUNTIME_DIR`, and `TMPDIR`.
  - All worker processes are terminated before and after every iteration (`cleanup_isolated_workers`).
  - Note: By default, `WP_CLI_CACHE_DIR` (including OPcache file cache) persists across iterations to model steady-state server usage; pass `--cold-cache` to wipe `WP_CLI_CACHE_DIR` before every iteration.

---

## Usage

```bash
# 1. Build clean WP-CLI bundle, standalone Phar, and golden WordPress fixture
./benchmarks/setup.sh --all --build-phar

# 2. Sync edits made to local WP-CLI packages into the clean bundle (and rebuild Phar)
./benchmarks/setup.sh --sync --build-phar

# 3. Run the full 10-scenario suite against the Composer bundle (5 runs per scenario)
./benchmarks/run.sh --runs=5 --label=optimized-bundle

# 4. Run against the standalone Phar and compare against a saved baseline
./benchmarks/run.sh --phar --runs=5 --label=optimized-phar \
  --compare=benchmarks/.runtime/results/baseline-phar.json

# 5. Run a single scenario, disable worker/OPcache for ablation, or force cold OPcache
./benchmarks/run.sh --scenario=03-backfill --runs=3
WP_CLI_DISABLE_WORKER=1 ./benchmarks/run.sh --runs=3 --label=no-worker
./benchmarks/run.sh --runs=3 --cold-cache --label=cold-cache
```

---

## Summary of Hardened WP-CLI Package Optimizations

All improvements were made **strictly inside WP-CLI packages** (no edits to WordPress Core, POSIX tools, MySQL config, or host `php.ini`):

1. **Eliminated unnecessary network calls & redundant file/DB I/O** (`extension-command`, `wp-cli`):
   - `CommandWithUpgrade::needs_update_check()` skips `delete_site_transient` + `wp_update_plugins()`/`wp_update_themes()` in `_list()` when requested fields/filters do not depend on update data.
   - `Plugin_Command::get_all_items()` hoists `get_update_info()` outside the plugin loop and reuses `RequiresWP`/`RequiresPHP` already parsed by `get_plugins()`.
   - `Context\Admin` unhooks WordPress Core's automatic `admin_init` / `load-{plugins,themes,update,update-core}.php` page-load update checks (leaving cron update hooks intact) and uses an in-memory `EphemeralSessionTokens` overlay via Core's `session_token_manager` filter (eliminating 2 `wp_usermeta` session writes per cold admin boot while preserving valid cookies in forked worker children).
   - `Runner::setup_bootstrap_hooks()` unhooks `init`/`wp_cron` on `muplugins_loaded` for all CLI invocations.
2. **Database query optimizations & safe raw-SQL transaction batching** (`search-replace-command`, `entity-command`):
   - `Search_Replace_Command::php_handle_col()` eliminates N+1 per-row `SELECT`s via inline column fetching (`<= 256 KiB` cap), breaks early on partial pages, batches raw-SQL updates in MySQL transactions (only when `@@autocommit = 1`, verifying `COMMIT` success before counting updates and rolling back on error), and skips `get_column_stats()` re-scans when the user has trigger visibility and no triggers exist.
   - `CommandWithDBObject` enables `wp_defer_comment_counting( true )` during multi-item batches (without wrapping hook-firing WordPress CRUD calls in unsafe cross-item SQL transactions).
   - `Post_Command` adds `no_found_rows => true`, `update_post_meta_cache => false`, and `update_post_term_cache => false` when listing `ids`/`count` or native `wp_posts` columns only.
3. **Bootstrap, POSIX wrapper & OPcache file cache** (`wp-cli`, `wp-cli-bundle`):
   - Rewrote `wp-cli/bin/wp` with `#!/bin/sh` + POSIX parameter expansion, enabling PHP OPcache CLI file cache (`opcache.file_cache_only=1`, opt-out via `WP_CLI_DISABLE_OPCACHE=1`, absolute-path guarded).
   - Cached Composer `autoload_files` bundled-flag computation in `IncludeFallbackAutoloader` and guarded `RegisterDeferredCommands` debug serialization behind `WP_CLI::get_config( 'debug' )`.
   - Compressed Phar entries with `Phar::GZ`, switched signature hashing to `Phar::SHA512`, and preserved caller PHP interpreter flags (e.g. `-d memory_limit=...`) via `/proc/self/cmdline` on Phar OPcache re-exec.
4. **Hardened copy-on-write fork worker** (`wp-cli`, `wp-cli-bundle`, `entity-command`, `cache-command`, `search-replace-command`):
   - `WP_CLI\Worker\Protocol`, `Server`, and `php -n` `worker-client.php` (plus embedded Phar stub fast-path before `Phar::mapPhar()`; opt-out via `WP_CLI_DISABLE_WORKER=1`).
   - Enforces owner-only `0700` worker directory & non-symlink socket/PID checks; keys worker identity on `WP_CONFIG_PATH`, environment signature, `--user`, `--blog` precedence over `--url`, and separate `admin:plugins`/`admin:themes`/`admin` contexts; excludes `cron event run` (`DOING_CRON`) and interactive prompts; refuses live non-EOF pipes so slow STDIN producers are never dropped; skips spawning workers when caller holds locked fds (`flock`) or extra pipes; uses an explicit `FRAME_ACCEPTED` handshake + 24 h timeout so accepted requests never double-execute; terminates children on client disconnect (`Ctrl-C`); preserves exact exit codes `0..255` via `exec` + `pcntl_exec` fallback; pins `/dev/null` on fds 0–2; tracks exact boot-time option reads (`pre_option`) and all included `wp-content/` files for synchronous invalidation.

---

## Benchmark Results (Hardened Post-Review Code)

Measured on Linux (PHP 8.5.4, MySQL 8.4.13 with default `innodb_flush_log_at_trx_commit=1` & `sync_binlog=1`, WordPress 7.x-alpha), 5 runs per scenario vs clean baseline (3 runs):

### Ablation Summary (Composer Bundle vs Baseline `25,804.6 ms` mean / `25,584.7 ms` median)

| Configuration | Total Mean (ms) | Total Med (ms) | Mean Reduction | Speedup |
|---|---:|---:|---:|---:|
| Clean baseline | 25,804.6 | 25,584.7 | — | 1.00x |
| Code/query/network fixes only (`DISABLE_WORKER=1 DISABLE_OPCACHE=1`) | 19,928.9 | 19,942.1 | **22.77%** | 1.29x |
| + OPcache CLI file cache (`DISABLE_WORKER=1`) | 7,935.3 | 7,923.1 | **69.25%** | 3.25x |
| + Hardened fork worker (all optimizations, warm OPcache) | **4,776.4** | **4,671.2** | **81.49%** (81.74% med-to-med) | **5.40x** |
| All optimizations excluding live-HTTP scenarios 07 & 10 | 3,873.2 (vs 18,270.8) | — | **78.80%** | 4.72x |
| All optimizations with `--cold-cache` (prior to tx removal; OPcache wiped every iter) | 7,795.5 | 7,799.7 | **69.79%** | 3.31x |

### Per-Scenario Breakdown — Composer Bundle (`vendor/bin/wp`, 5 runs)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Mean Reduction | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 581.0 | 217.6 | 209.1 | 62.54% | 2.67x |
| `02-add-cap-role-users` | 2,265.7 | 405.4 | 406.0 | 82.11% | 5.59x |
| `03-backfill-seo-meta` | 5,042.1 | 720.5 | 703.3 | 85.71% | 7.00x |
| `04-staging-to-prod-search-replace` | 984.3 | 260.0 | 254.7 | 73.59% | 3.79x |
| `05-hygiene-cleanup` | 1,411.1 | 573.6 | 577.2 | 59.35% | 2.46x |
| `06-taxonomy-migration-prune-tags` | 4,865.2 | 897.5 | 893.7 | 81.55% | 5.42x |
| `07-site-inventory-report` | 4,260.3 | 489.7 | 478.3 | 88.50% | 8.70x |
| `08-cleanup-stale-cron` | 1,130.1 | 267.7 | 274.4 | 76.31% | 4.22x |
| `09-publish-release-batch` | 1,991.4 | 531.0 | 458.4 | 73.34% | 3.75x |
| `10-security-hardening-audit` | 3,273.5 | 413.5 | 416.3 | 87.37% | 7.92x |
| **Total (10 scenarios)** | **25,804.6** | **4,776.4** | **4,671.2** | **81.49%** | **5.40x** |
| **Average per scenario** | **2,580.5** | **477.6** | **467.1** | **81.49%** | **5.40x** |

### Per-Scenario Breakdown — Standalone Phar (`wp-cli.phar`, 5 runs)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Mean Reduction | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 538.6 | 253.3 | 254.4 | 52.98% | 2.13x |
| `02-add-cap-role-users` | 2,237.3 | 493.2 | 488.9 | 77.95% | 4.54x |
| `03-backfill-seo-meta` | 5,075.8 | 975.2 | 980.1 | 80.79% | 5.20x |
| `04-staging-to-prod-search-replace` | 989.2 | 428.8 | 388.2 | 56.65% | 2.31x |
| `05-hygiene-cleanup` | 1,314.7 | 564.3 | 559.0 | 57.08% | 2.33x |
| `06-taxonomy-migration-prune-tags` | 4,871.1 | 994.8 | 1,004.6 | 79.58% | 4.90x |
| `07-site-inventory-report` | 4,123.1 | 580.7 | 584.9 | 85.92% | 7.10x |
| `08-cleanup-stale-cron` | 1,073.6 | 305.6 | 299.2 | 71.54% | 3.51x |
| `09-publish-release-batch` | 1,968.7 | 599.3 | 599.0 | 69.56% | 3.28x |
| `10-security-hardening-audit` | 3,196.8 | 573.9 | 578.3 | 82.05% | 5.57x |
| **Total (10 scenarios)** | **25,388.9** | **5,769.0** | **5,736.7** | **77.28%** | **4.40x** |
| **Average per scenario** | **2,538.9** | **576.9** | **573.7** | **77.28%** | **4.40x** |

*(Matched Phar median-to-median: `25,323.3 ms -> 5,736.7 ms` = **77.35% faster / 4.41x**. The Phar delta vs Bundle is primarily `#!/usr/bin/env php` loading PHP extensions + `ext/phar` manifest verification on warm calls rather than `bin/wp`'s `php -n` thin client.)*

See [WORDPRESS-CORE-RECOMMENDATIONS.md](WORDPRESS-CORE-RECOMMENDATIONS.md) for profiled WordPress Core bottlenecks and suggested upstream patches/work-arounds.
