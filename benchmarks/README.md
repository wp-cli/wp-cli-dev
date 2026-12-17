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

## Prerequisites & Configuration

- **System tools**: `bash`, `php` (>= 7.2.24; benchmarks below used PHP 8.5.4 with `Zend OPcache` and `pcntl`/`posix`), `composer`, `mysql`, `mysqldump`, and standard POSIX utilities (`awk`, `cut`, `head`, `paste`, `sort`, `tail`, `xargs`).
- **Workspace checkouts**: `wordpress-core/` present in the `wp-cli-dev` root; root `vendor/` installed (`composer install`) when using `--build-phar`.
- **Database environment variables** (override defaults in `benchmarks/lib/common.sh` for your machine):
  - `BENCH_DB_NAME` (default `wt_cli_bench`; must match `^wt_cli_bench[A-Za-z0-9_]*$`)
  - `BENCH_DB_USER` (default `agent`)
  - `BENCH_DB_PASS` (default empty)
  - `BENCH_DB_HOST` (default `localhost`)

---

## Fixture & Isolation Guarantees

- **Clean production-equivalent WP-CLI target**: `benchmarks/setup.sh` creates an isolated Composer install of `wp-cli/wp-cli-bundle` under `benchmarks/.runtime/bundle/` mirroring the local WP-CLI packages without dev-only dependencies (`wp-cli/restful`, `phpunit`, `.maintenance/`). Pass `--build-phar` to also build a standalone `benchmarks/.runtime/wp-cli.phar`.
- **Deterministic, non-expiring WordPress fixture**: Created by `benchmarks/lib/build-fixture.php` against an isolated database (`wt_cli_bench`) with 6 synthetic plugins (4 active including 2 `legacy-*`, 2 inactive), active core theme (`twentytwentyfive` or fallback), 25 users across roles, 150 published posts, 25 drafts, 15 pages, 40 revisions, 80 comments (20 spam), 80+ options (11 serialized with staging URLs), 40 transients (25 expired, 15 live with +10-year TTL), and 5 custom cron hooks (3 `legacy_*`, scheduled +10 years ahead).
- **Database safety guard**: `assert_safe_bench_db()` (called before destructive resets in `setup.sh` and `reset_fixture_state()`) requires `BENCH_DB_NAME` to match `^wt_cli_bench[A-Za-z0-9_]*$` and verifies the `_wp_cli_bench_fixture=1` ownership marker (written at the start of `build-fixture.php`) before dropping any non-empty database. `reset_fixture_state()` additionally verifies `golden/site/wp-config.php` exists and targets `BENCH_DB_NAME`.
- **Strict per-iteration isolation**:
  - Dedicated `wp-cli.yml` inside the fixture site plus `WP_CLI_CONFIG_PATH=/dev/null` (prevents `~/.wp-cli/config.yml` or parent `wp-cli-dev/wp-cli.yml` leakage).
  - Dedicated `WP_CLI_WORKER_DIR`, `WP_CLI_CACHE_DIR`, `WP_CLI_PACKAGES_DIR`, `XDG_RUNTIME_DIR`, and `TMPDIR`, with non-interactive `</dev/null` STDIN and `WP_CLI_ENABLE_WORKER`/`WP_CLI_DISABLE_WORKER`/`WP_CLI_DISABLE_OPCACHE` recorded in output JSON.
  - All worker processes are terminated before and after every iteration (`cleanup_isolated_workers`).
  - Note on network calls: Baseline runs include live HTTPS calls to `api.wordpress.org` in scenarios 07 & 10 (plus non-blocking `wp_cron` loopback POST attempts to `http://example.com/wp-cron.php` on baseline runs prior to the `wp_cron` unhook). Both overall and ex-07/10 totals are reported below.
  - Note on cache persistence: By default, `WP_CLI_CACHE_DIR` (including OPcache file cache) persists across iterations to model steady-state server usage; pass `--cold-cache` to wipe `WP_CLI_CACHE_DIR` before every iteration.

---

## Usage & Reproducing Baseline vs Optimized

```bash
# 0. (Optional) Capture clean baseline while sub-repos are on upstream `main`:
BENCH_DB_USER=root ./benchmarks/setup.sh --all --build-phar
BENCH_DB_USER=root ./benchmarks/run.sh --runs=3 --label=baseline-bundle
BENCH_DB_USER=root ./benchmarks/run.sh --phar --runs=3 --label=baseline-phar

# 1. After switching sub-repos to optimization branches, sync bundle & rebuild Phar:
./benchmarks/setup.sh --sync --build-phar

# 2. Run Phase 1 stateless optimizations (default, no fork worker, 5 runs):
./benchmarks/run.sh --runs=5 --label=final-phase1-bundle \
  --compare=benchmarks/.runtime/results/baseline-bundle.json

# 3. Run Phase 1 + Phase 2 opt-in fork worker (Composer bundle, 5 runs):
WP_CLI_ENABLE_WORKER=1 ./benchmarks/run.sh --runs=5 --label=final-worker-bundle \
  --compare=benchmarks/.runtime/results/baseline-bundle.json

# 4. Run against the standalone Phar (opt-in worker, 5 runs):
WP_CLI_ENABLE_WORKER=1 ./benchmarks/run.sh --phar --runs=5 --label=final-worker-phar \
  --compare=benchmarks/.runtime/results/baseline-phar.json

# 5. Code/query/network fixes only (no worker, no OPcache) or cold cache:
WP_CLI_DISABLE_OPCACHE=1 ./benchmarks/run.sh --runs=3 --label=final-code-only
./benchmarks/run.sh --runs=3 --cold-cache --label=cold-cache
```

---

## Summary of WP-CLI Package Optimizations (Companion PRs)

All improvements were made **strictly inside WP-CLI packages** (no edits to WordPress Core, POSIX tools, MySQL config, or host `php.ini`), split into independently reviewable package PRs tracked in `wp-cli/wp-cli#6522`:

1. **Phase 1 — Stateless Core Bootstrap, Admin Context, & OPcache (`wp-cli/wp-cli#6525`)**:
   - Rewrote `wp-cli/bin/wp` with `#!/bin/sh` + POSIX parameter expansion and owner-only `0700` non-symlink OPcache CLI file cache (`opcache.file_cache_only=1`, opt-out via `WP_CLI_DISABLE_OPCACHE=1`).
   - `Context\Admin` unhooks Core's automatic `admin_init` / `load-{plugins,themes,update,update-core}.php` page-load update checks (leaving cron update hooks intact) and registers `EphemeralSessionTokens` via Core's `session_token_manager` filter (eliminating 2 `wp_usermeta` session writes per admin boot while stripping ephemeral verifiers in `update_sessions()`).
   - `Runner::setup_bootstrap_hooks()` unhooks `init`/`wp_cron` on `muplugins_loaded`.
   - Cached Composer `autoload_files` bundled-flag checks in `IncludeFallbackAutoloader` and guarded `RegisterDeferredCommands` debug serialization.
2. **Command Package Query, Network, & Exit Optimizations (`extension-command#582`, `entity-command#711`, `search-replace-command#271`, `cache-command#141`)**:
   - `CommandWithUpgrade::needs_update_check()` skips forced transient deletion and remote `wp_update_plugins()`/`wp_update_themes()` calls in `_list()` when requested fields/filters do not depend on update metadata; `Plugin_Command::get_all_items()` hoists `get_update_info()` and reuses parsed plugin headers.
   - `Post_Command` adds `no_found_rows => true` on ID/count queries and disables meta/term cache priming in `query_posts_in_chunks()` when only native `wp_posts` columns are requested; `CommandWithDBObject` defers comment counting with a shutdown flush guard (no unsafe cross-item CRUD SQL transactions) and uses `WP_CLI::halt()`.
   - `Search_Replace_Command::php_handle_col()` fetches column values inline (`<= 16 KiB` cap so 500-row chunks stay well within `memory_limit=128M`), batches raw-SQL updates in bounded MySQL transactions (`<= 256 KiB`/row, `<= 2 MiB`/batch, `@@autocommit = 1`) with `$wpdb->dbh->thread_id` tracking and autocommit replay on error/deadlock/reconnect/`COMMIT` failure, and scopes `SHOW GRANTS` trigger visibility checks to `DB_NAME`.
   - `Cache_Command`, `Transient_Command`, `Option_Command`, `Site_Option_Command`, and `CommandWithMeta` replace raw `exit`/`die` with `WP_CLI::halt()`.
3. **Phar Stub OPcache Re-exec & Opt-in Worker Dispatch (`wp-cli/wp-cli-bundle#1248`)**:
   - Adds Linux flag-preserving OPcache CLI file-cache re-exec in `utils/make-phar.php` (owner-only `0700` non-symlink dir, skips `--skip-wordpress`/non-WP commands/`-n`/`-c`/`-d opcache.*`, unsets `WP_CLI_PHAR_OPCACHE_EXEC` for child commands, leaves archive entries uncompressed and existing `Phar::SHA512` unchanged) and embeds PHP 5.6-parseable opt-in `Worker\Protocol` dispatch gated behind `PHP_VERSION_ID >= 70224 && WP_CLI_ENABLE_WORKER`.
4. **Phase 2 — Opt-in Hardened Copy-on-Write Fork Worker (`wp-cli/wp-cli#6524`, stacked on `#6525`)**:
   - Opt-in via `WP_CLI_ENABLE_WORKER=1` (overridable via `WP_CLI_DISABLE_WORKER=1`).
   - Concurrent non-blocking event loop (`MAX_CONCURRENT_JOBS = 16`) with backpressure-aware client writes (no short write timeout), direct-child `WNOHANG` completion (background grandchildren cannot hang clients/workers), owner-only `0700` non-symlink sockets & `.lock` cleanup, `/proc/self` UID resolution, `FRAME_ACCEPTED` handshake + 24 h timeout, skip on external `object-cache.php`/`db.php` drop-ins or advisory `flock` fds or TTY/piped STDIN, `--debug`/`--user`/`--blog`/`WP_CONFIG_PATH`/env keying, `wp-cli.yml` default preservation, and `WP_CONTENT_DIR` + `mtime:ctime:size:ino` invalidation.

---

## Final Benchmark Results (Exact Final PR Code)

Measured on Linux (PHP 8.5.4, MySQL 8.4.13 with default `innodb_flush_log_at_trx_commit=1` & `sync_binlog=1`, WordPress 7.x-alpha). Run counts are listed per row.

### Ablation Summary (Composer Bundle vs Baseline `25,804.7 ms` mean / `25,585.1 ms` median)

| Configuration | Runs | Total Mean (ms) | Total Med (ms) | Mean Reduction | Med Reduction | Speedup (Mean) |
|---|---:|---:|---:|---:|---:|---:|
| Clean baseline (`main`) | 3 | 25,804.7 | 25,585.1 | — | — | 1.00x |
| Code/query/network fixes only (`WP_CLI_DISABLE_OPCACHE=1`, no worker) | 3 | 21,219.7 | 20,656.5 | **17.77%** | **19.26%** | 1.22x |
| **Phase 1 default** (stateless fixes + OPcache CLI cache, no worker) | 5 | 8,247.8 | 8,241.1 | **68.04%** | **67.79%** | **3.13x** |
| **Phase 1 + Phase 2 opt-in worker** (`WP_CLI_ENABLE_WORKER=1`) | 5 | **4,841.7** | **4,833.7** | **81.24%** | **81.11%** | **5.33x** |
| Phase 1 + Phase 2 excluding live-HTTP scenarios 07 & 10 | 5 | 3,914.2 (vs 18,270.8) | — | **78.58%** | — | **4.67x** |

### Per-Scenario Breakdown — Composer Bundle (`WP_CLI_ENABLE_WORKER=1`, 5 runs vs 3-run baseline)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Mean Reduction | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 581.0 | 227.2 | 217.7 | 60.88% | 2.56x |
| `02-add-cap-role-users` | 2,265.7 | 398.5 | 399.2 | 82.41% | 5.69x |
| `03-backfill-seo-meta` | 5,042.1 | 746.1 | 742.1 | 85.20% | 6.76x |
| `04-staging-to-prod-search-replace` | 984.3 | 260.1 | 256.8 | 73.57% | 3.78x |
| `05-hygiene-cleanup` | 1,411.1 | 591.5 | 596.1 | 58.08% | 2.39x |
| `06-taxonomy-migration-prune-tags` | 4,865.2 | 890.6 | 895.1 | 81.69% | 5.46x |
| `07-site-inventory-report` | 4,260.3 | 464.1 | 459.6 | 89.11% | 9.18x |
| `08-cleanup-stale-cron` | 1,130.1 | 246.0 | 245.7 | 78.23% | 4.59x |
| `09-publish-release-batch` | 1,991.4 | 554.0 | 552.9 | 72.18% | 3.59x |
| `10-security-hardening-audit` | 3,273.5 | 463.5 | 468.4 | 85.84% | 7.06x |
| **Total (10 scenarios)** | **25,804.7** | **4,841.7** | **4,833.7** | **81.24%** | **5.33x** |
| **Average per scenario** | **2,580.5** | **484.2** | **483.4** | **81.24%** | **5.33x** |

### Per-Scenario Breakdown — Standalone Phar (`WP_CLI_ENABLE_WORKER=1`, uncompressed, 5 runs vs 3-run baseline)

| Scenario | Baseline Mean (ms) | Optimized Mean (ms) | Optimized Med (ms) | Mean Reduction | Speedup |
|---|---:|---:|---:|---:|---:|
| `01-delete-oldest-drafts` | 538.6 | 279.7 | 277.9 | 48.08% | 1.93x |
| `02-add-cap-role-users` | 2,237.3 | 532.1 | 519.7 | 76.22% | 4.20x |
| `03-backfill-seo-meta` | 5,075.8 | 998.4 | 999.7 | 80.33% | 5.08x |
| `04-staging-to-prod-search-replace` | 989.2 | 331.4 | 323.7 | 66.50% | 2.98x |
| `05-hygiene-cleanup` | 1,314.7 | 640.3 | 623.2 | 51.30% | 2.05x |
| `06-taxonomy-migration-prune-tags` | 4,871.1 | 1,041.0 | 1,035.4 | 78.63% | 4.68x |
| `07-site-inventory-report` | 4,123.1 | 609.4 | 611.7 | 85.22% | 6.77x |
| `08-cleanup-stale-cron` | 1,073.6 | 304.1 | 304.9 | 71.67% | 3.53x |
| `09-publish-release-batch` | 1,968.7 | 605.9 | 609.0 | 69.22% | 3.25x |
| `10-security-hardening-audit` | 3,196.8 | 583.2 | 580.2 | 81.76% | 5.48x |
| **Total (10 scenarios)** | **25,388.9** | **5,925.5** | **5,885.4** | **76.66%** | **4.28x** |
| **Average per scenario** | **2,538.9** | **592.6** | **588.5** | **76.66%** | **4.28x** |

*(Matched Phar median-to-median: `25,323.3 ms -> 5,885.4 ms` = **76.76% faster / 4.30x**.)*

See [WORDPRESS-CORE-RECOMMENDATIONS.md](WORDPRESS-CORE-RECOMMENDATIONS.md) for profiled WordPress Core bottlenecks and suggested upstream patches/work-arounds.
