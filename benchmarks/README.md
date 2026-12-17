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
- **Deterministic WordPress fixture**: Created by `benchmarks/lib/build-fixture.php` against an isolated database (`wt_cli_bench`) with 6 synthetic plugins (4 active including 2 `legacy-*`, 2 inactive), `twentytwentyfive` theme, 25 users across roles, 150 published posts, 25 drafts, 15 pages, 40 revisions, 80 comments (20 spam), 80+ options (11 serialized with staging URLs), 40 transients (25 expired), and 5 custom cron hooks (3 `legacy_*`).
- **Strict per-iteration isolation**:
  - Dedicated `wp-cli.yml` inside the fixture site (prevents walking up into `wp-cli-dev/wp-cli.yml`).
  - Dedicated `WP_CLI_WORKER_DIR`, `WP_CLI_CACHE_DIR`, `WP_CLI_PACKAGES_DIR`, `XDG_RUNTIME_DIR`, and `TMPDIR`.
  - All worker processes are terminated before and after every iteration (`cleanup_isolated_workers`).
  - Every iteration restores `wt_cli_bench` from `golden/fixture.sql` and restores mutable site files before starting the timer, then verifies exact DB/file post-conditions after stopping the timer.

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

# 5. Run a single scenario or force an empty OPcache directory before every iteration
./benchmarks/run.sh --scenario=03-backfill --runs=3
./benchmarks/run.sh --runs=3 --cold-cache --label=cold-cache
```

---

## Summary of WP-CLI Package Optimizations

All improvements were made **strictly inside WP-CLI packages** (no edits to WordPress Core, POSIX tools, MySQL config, PHP ini, or the 10 benchmark scenarios):

1. **Eliminated unnecessary network calls & redundant file I/O** (`extension-command`, `wp-cli`):
   - `CommandWithUpgrade::needs_update_check()` skips `delete_site_transient` + `wp_update_plugins()`/`wp_update_themes()` in `_list()` when requested fields/filters do not depend on update data.
   - `Plugin_Command::get_all_items()` hoists `get_update_info()` outside the plugin loop and reuses `RequiresWP`/`RequiresPHP` already parsed by `get_plugins()`.
   - `Context\Admin` unhooks WordPress Core's automatic `admin_init` / `load-{plugins,themes,update,update-core}.php` update checks during simulated CLI admin bootstrap.
   - `Runner::setup_bootstrap_hooks()` unhooks `init`/`wp_cron` on `muplugins_loaded` for all CLI invocations to prevent WordPress 6.9+/7.x `_wp_cron()` shutdown loopback HTTP stalls.
2. **Database query & InnoDB transaction batching** (`search-replace-command`, `entity-command`):
   - `Search_Replace_Command::php_handle_col()` eliminates N+1 per-row `SELECT`s via inline column fetching (`<= 256 KiB` threshold), breaks early on partial pages, wraps chunked updates in lazy MySQL transactions, and skips full-table `get_column_stats()` re-scans when the table has no triggers (`SHOW TRIGGERS LIKE`).
   - `CommandWithDBObject::_update()`/`_delete()`, `CommandWithTerms`, and `Term_Command::delete()` batch multi-query mutations into chunked `START TRANSACTION`/`COMMIT` blocks and defer comment counting on multi-item batches.
   - `Post_Command` adds `no_found_rows => true`, `update_post_meta_cache => false`, and `update_post_term_cache => false` when listing `ids`/`count` or native `wp_posts` columns only.
3. **Bootstrap, POSIX wrapper & OPcache file cache** (`wp-cli`, `wp-cli-bundle`):
   - Rewrote `wp-cli/bin/wp` with `#!/bin/sh` + POSIX parameter expansion (zero extra subshells), enabling PHP OPcache CLI file cache (`opcache.file_cache_only=1`, opt-out via `WP_CLI_DISABLE_OPCACHE=1`).
   - Cached Composer `autoload_files` bundled-flag computation in `IncludeFallbackAutoloader` and guarded `RegisterDeferredCommands` debug serialization behind `WP_CLI::get_config( 'debug' )`.
   - Compressed Phar archive entries with `Phar::GZ` and switched signature hashing to `Phar::SHA512` in `make-phar.php`.
4. **Transparent copy-on-write fork worker** (`wp-cli`, `wp-cli-bundle`, `entity-command`, `cache-command`, `search-replace-command`):
   - Added `WP_CLI\Worker\Protocol`, `WP_CLI\Worker\Server`, and thin `php -n` `worker-client.php` (plus embedded Phar stub fast-path before `Phar::mapPhar()`).
   - After a cold command loads WordPress, a short-lived idle-expiring background worker forks copy-on-write children per subsequent command with fresh DB connections, flushed object caches, refreshed `wp_roles()`, and early exit reporting (avoiding ~10 ms Zend `M_SHUTDOWN` wait, supported by converting raw `die(1)`/`exit` calls to `WP_CLI::halt()`).
   - Tracks exact boot-time option reads via `pre_option` plus plugin/theme/file mtimes, synchronously invalidating site workers before returning whenever boot-dependent state changes. Can be disabled via `WP_CLI_DISABLE_WORKER=1`.

---

## Benchmark Results

Measured on Linux (PHP 8.5.4, MySQL 8.4.13 with default `innodb_flush_log_at_trx_commit=1` & `sync_binlog=1`, WordPress 7.x-alpha), 5 runs per scenario after clean baseline capture (3 runs):

### Composer Bundle (`vendor/bin/wp`)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Reduction (Mean) | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 581.0 | 178.3 | 174.1 | 69.31% | 3.26x |
| `02-add-cap-role-users` | 2,265.7 | 416.3 | 415.1 | 81.63% | 5.44x |
| `03-backfill-seo-meta` | 5,042.1 | 749.4 | 733.0 | 85.14% | 6.73x |
| `04-staging-to-prod-search-replace` | 984.3 | 244.7 | 242.4 | 75.14% | 4.02x |
| `05-hygiene-cleanup` | 1,411.1 | 252.9 | 252.8 | 82.08% | 5.58x |
| `06-taxonomy-migration-prune-tags` | 4,865.2 | 670.6 | 667.0 | 86.22% | 7.25x |
| `07-site-inventory-report` | 4,260.3 | 412.6 | 403.9 | 90.32% | 10.33x |
| `08-cleanup-stale-cron` | 1,130.1 | 241.6 | 236.7 | 78.62% | 4.68x |
| `09-publish-release-batch` | 1,991.4 | 356.4 | 356.5 | 82.10% | 5.59x |
| `10-security-hardening-audit` | 3,273.5 | 464.5 | 468.9 | 85.81% | 7.05x |
| **Total (10 scenarios)** | **25,804.6** | **3,987.3** | **3,950.3** | **84.55%** | **6.47x** |
| **Average per scenario** | **2,580.5** | **398.7** | **395.0** | **84.55%** | **6.47x** |

*(Mean of per-scenario % reductions: **81.64%**. With `--cold-cache`, wiping `WP_CLI_CACHE_DIR` before every iteration so OPcache writes 600+ `.php.bin` files on call #1 of every scenario: `25,804.6 ms -> 7,795.5 ms`, **69.79% faster / 3.31x**.)*

### Standalone Phar (`wp-cli.phar`)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Reduction (Mean) | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 538.6 | 196.6 | 190.6 | 63.51% | 2.74x |
| `02-add-cap-role-users` | 2,237.3 | 492.5 | 494.5 | 77.99% | 4.54x |
| `03-backfill-seo-meta` | 5,075.8 | 982.0 | 985.8 | 80.65% | 5.17x |
| `04-staging-to-prod-search-replace` | 989.2 | 319.4 | 318.9 | 67.71% | 3.10x |
| `05-hygiene-cleanup` | 1,314.7 | 437.8 | 387.9 | 66.70% | 3.00x |
| `06-taxonomy-migration-prune-tags` | 4,871.1 | 918.2 | 876.0 | 81.15% | 5.31x |
| `07-site-inventory-report` | 4,123.1 | 517.4 | 512.4 | 87.45% | 7.97x |
| `08-cleanup-stale-cron` | 1,073.6 | 283.2 | 273.5 | 73.62% | 3.79x |
| `09-publish-release-batch` | 1,968.7 | 461.1 | 457.1 | 76.58% | 4.27x |
| `10-security-hardening-audit` | 3,196.8 | 568.7 | 567.8 | 82.21% | 5.62x |
| **Total (10 scenarios)** | **25,388.9** | **5,176.9** | **5,064.6** | **79.61%** | **4.90x** |
| **Average per scenario** | **2,538.9** | **517.7** | **506.5** | **79.61%** | **4.90x** |

*(Median total `5,064.6 ms` = **80.05% faster / 5.01x**; prior jitter-free 5-run Phar mean: `5,020.8 ms` = **80.22% faster / 5.06x**.)*

See [WORDPRESS-CORE-RECOMMENDATIONS.md](WORDPRESS-CORE-RECOMMENDATIONS.md) for profiled WordPress Core bottlenecks and suggested upstream patches/work-arounds.
