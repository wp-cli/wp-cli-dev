# WordPress Core Bottlenecks: Suggested Patches & Work-Arounds

During profiling of the 10 common WP-CLI site-administrator scenarios (PHP 8.5.4, MySQL 8.4.13 with default `innodb_flush_log_at_trx_commit=1` and `sync_binlog=1`, WordPress 7.x-alpha), we measured where cold-start and per-command wall time is spent inside WordPress Core itself. WordPress Core was left unmodified throughout our benchmarking; below are the verified Core bottlenecks worth addressing upstream, together with safe patch sketches and practical work-arounds.

---

## 1. Eager Loading of ~530 PHP Files in `wp-settings.php` & `wp-admin/includes/` (No Autoloader)

### Measurement
- On our benchmark fixture (4 synthetic plugins + `twentytwentyfive`), a single cold WordPress load executes **~500 PHP files** in `wp-settings.php` (`wp-includes/`, active plugins, and theme), plus WP-CLI itself unconditionally loads `wp-admin/includes/admin.php` (~30 files) in `Runner::load_wordpress()` even in ordinary CLI context (**~530 files total**).
- **Uncached (default PHP CLI with `opcache.enable_cli=Off`)**: ~158 ms per cold invocation (~104 ms before `muplugins_loaded`, ~36 ms through `init`/`wp_loaded`, plus ~18 ms for `wp-admin/includes/admin.php`).
- **With OPcache file cache (`opcache.file_cache_only=1`)**: drops to ~37 ms (~4.3x faster), though top-level procedural setup and class registration still run on every cold process.

### Suggested Core Patch
- Introduce a build-time classmap autoloader for `wp-includes/` classes that are unused on most CLI/REST requests (such as `WP_REST_*`, `WP_Block_*`, `WP_HTML_*`, `WP_Theme_JSON*`, `WP_Interactivity_API*`, `WP_Font_*`, `WP_Sitemaps*`, `WP_Customize_*`, `WP_Navigation_*`, and `WP_Widget_*`).
- Pair with lazy loading of `wp-admin/includes/*.php` in Core and WP-CLI (`Runner.php`) so admin UI helpers are only loaded when called.

### Current WP-CLI Work-Around
- Built on `#6439`'s opt-in PHP OPcache CLI file-based bytecode caching (`WP_CLI_OPCACHE=1`, `opcache.file_cache_only=1`, `opcache.validate_timestamps=1`, owner-only `0700` dir) with a warm zero-restart fast path in `bin/wp` (`#6525`, `opcache.revalidate_freq=0`).
- Added an opt-in copy-on-write fork worker (`WP_CLI\Worker\Server` / `Protocol`, enabled via `WP_CLI_ENABLE_WORKER=1`) to amortize WordPress bootstrap across consecutive CLI invocations on the same site.

---

## 2. Eager Frontend & Block Editor `init` Registration Executing in CLI

### Measurement
Profiling `do_action( 'init' )` during a CLI command showed **~10.4 ms uncached (~7–8 ms even with OPcache)** spent registering browser/editor registries that most CLI commands never query:

| Hook callback on `init` | Where registered in Core | Measured cost | Purpose |
|---|---|---:|---|
| `register_core_block_style_handles()` | `wp-includes/blocks/index.php` | ~3.1 ms | Registers CSS handles for all core Gutenberg blocks |
| Core block registrations (e.g. legacy widget) | `wp-includes/blocks/*.php` | ~1.8 ms | Registers block editor metadata & scripts |
| `_register_theme_block_patterns()` | `wp-includes/block-patterns.php` | ~0.7 ms | Scans active theme `patterns/` directory |
| `_wp_register_default_icons()` | `wp-includes/default-filters.php` | ~0.6 ms | Registers default UI SVG icon collection |
| `wp_widgets_init()` / `WP_Block_Supports::init()` / scripts & styles | `wp-includes/default-filters.php` | ~1.5–4.0 ms | Frontend & Customizer widget/script registries |

### Suggested Core Patch
Prefer **lazy initialization on first registry access** rather than a blanket `WP_CLI` skip — a blanket CLI gate could change rendered output for `wp cron event run`, `wp eval`, or email/block-rendering CLI commands:
- Defer `register_core_block_style_handles()`, `_register_theme_block_patterns()`, and `_wp_register_default_icons()` until the first call to `WP_Block_Styles_Registry`, `WP_Block_Patterns_Registry`, `WP_Icons_Registry`, or `wp_styles()` / `wp_enqueue_style()`.

### Work-Around for Site Administrators
For high-frequency CLI scripts that do not render blocks or query patterns/icons, passing `--skip-themes` already unhooks `_register_theme_block_patterns` in WP-CLI (`Runner.php`), and custom automation can unhook unused frontend registries explicitly when appropriate.

---

## 3. `wp_cron()` / `_wp_cron()` Loopback Request Attempt on CLI `shutdown`

### Behavior & Risk
- In WordPress Core (`wp-includes/cron.php`), `wp_cron()` hooks `_wp_cron()` onto `shutdown`, which invokes `spawn_cron()` whenever scheduled events are due and the cron lock is clear.
- Although `spawn_cron()` requests a non-blocking loopback (`blocking => false`, `timeout => 0.01`) and guards with a cron lock, Core's own docblock notes that the timeout "may end up taking 1 second" — and CLI processes should not be triggering web loopback pseudo-cron at all.

### Suggested Core Patch
Guard `wp_cron(): void` in `wp-includes/cron.php` against CLI execution (note the `void` return contract):

```php
// wp-includes/cron.php
function wp_cron() {
	if ( 'cli' === PHP_SAPI || ( defined( 'WP_CLI' ) && WP_CLI ) ) {
		return;
	}
	...
}
```
*(Explicit `wp cron event run` executes scheduled hooks directly and `wp cron test` inspects `DISABLE_WP_CRON` directly, so neither is affected.)*

### Current WP-CLI Work-Around
- `wp-cli/php/WP_CLI/Runner.php` unconditionally calls `remove_action( 'init', 'wp_cron' );` on `muplugins_loaded` for all CLI invocations (previously only when `ALTERNATE_WP_CRON` was set).

---

## 4. Automatic Admin Page-Load Update Checks Firing in CLI Admin Context

### Measurement
- WP-CLI's `Context\Auto` boots `wp plugin` and `wp theme` commands in `Context::ADMIN` (`$pagenow = 'plugins.php'` / `'themes.php'`).
- WordPress Core's `wp-includes/update.php` hooks `_maybe_update_core`, `_maybe_update_plugins`, and `_maybe_update_themes` onto `admin_init`, plus `wp_update_plugins`/`wp_update_themes` onto `load-plugins.php`/`load-themes.php`.
- When the update transient is absent or expired, this triggers **synchronous HTTPS requests to `api.wordpress.org` (~360–1,000+ ms)** even during read-only listings (`wp plugin list --field=name`) or when `--skip-update-check` is passed.

### Suggested Core Patch
Guard **only the automatic admin page-load hooks** in `wp-includes/update.php` when `WP_CLI` is active — do **not** return early from the whole file, because `wp-includes/update.php` also registers the scheduled cron callbacks (`wp_version_check`, `wp_update_plugins`, `wp_update_themes`, `wp_maybe_auto_update`, `wp_schedule_update_checks`) that sites running system cron via `wp cron event run --due-now` rely on:

```php
// wp-includes/update.php — guard ONLY the admin page-load hooks, NOT cron hooks:
if ( ( is_main_site() || is_network_admin() ) && ! wp_doing_ajax() && ( ! defined( 'WP_CLI' ) || ! WP_CLI ) ) {
	add_action( 'admin_init', '_maybe_update_core' );
	add_action( 'admin_init', '_maybe_update_plugins' );
	add_action( 'admin_init', '_maybe_update_themes' );
	add_action( 'load-plugins.php', 'wp_update_plugins' );
	add_action( 'load-themes.php', 'wp_update_themes' );
	add_action( 'load-update.php', 'wp_update_plugins' );
	add_action( 'load-update.php', 'wp_update_themes' );
	add_action( 'load-update-core.php', 'wp_update_plugins' );
	add_action( 'load-update-core.php', 'wp_update_themes' );
}
```

### Current WP-CLI Work-Around
- `wp-cli/php/WP_CLI/Context/Admin.php` unhooks only those admin page-load callbacks on `admin_init` at `PHP_INT_MIN` (leaving all cron update hooks intact).
- `extension-command/src/WP_CLI/CommandWithUpgrade.php` checks `needs_update_check()` so `_list()` skips `delete_site_transient` + `wp_update_plugins()`/`wp_update_themes()` when requested fields and filters do not depend on update metadata.

---

## 5. Unbatched Multi-Query InnoDB Writes in Core CRUD APIs

### Measurement
Under standard production MySQL 8.4 durability settings (`innodb_flush_log_at_trx_commit=1`, `sync_binlog=1`), every autocommit `INSERT`/`UPDATE`/`DELETE` incurs a **~2.5–3.8 ms disk fsync**. Core CRUD functions issue multiple independent write statements per single entity operation:

| Core API call | Total queries | Separate fsynced writes | Measured time (autocommit) |
|---|---:|---:|---:|
| `wp_update_post()` (draft -> publish) | 38 | 6 (`wp_posts`, `wp_term_taxonomy`, 2× `wp_postmeta`, revision `INSERT`, revision `guid` `UPDATE`) | ~32.1 ms |
| `wp_delete_post( $id, true )` | 22 | 3+ (`wp_term_relationships`, `wp_postmeta`, `wp_posts`) | ~13.3 ms |
| `wp_set_object_terms()` | 7 | 2 (`wp_term_relationships`, `wp_term_taxonomy` count) | ~6.1 ms |
| `wp_delete_comment( $id, true )` (×20) | ~120 | 40+ | ~120 ms |

### Suggested Core Patch & Safety Considerations
Wrapping multi-entity WordPress CRUD loops in ad-hoc outer transactions from WP-CLI is **unsafe** because plugin hooks (`before_delete_post`, `save_post`, etc.) can trigger non-DB side effects (unlinking attachments, external HTTP calls, persistent object-cache repopulation, or `wp_die()`/`exit()`) before commit, and `START TRANSACTION` in MySQL implicitly commits any pre-existing outer transaction.

Solving this cleanly belongs in **WordPress Core**:
- Add savepoint-aware transaction depth tracking on `wpdb` (`begin_transaction()` / `commit()` / `rollback()` checking `SELECT @@autocommit` for standard autocommit sessions and tracking nesting depth in PHP — note `@@in_transaction` is MariaDB-only and does not exist in MySQL) coupled with **post-commit cache invalidation & hook deferral** (`wp_after_commit` / transactional cache buffering) so single-entity compound writes (`wp_insert_post`, `wp_delete_post`, `wp_set_object_terms`, `wp_delete_comment`) flush the InnoDB log once without risking DB/cache divergence.
- Provide bulk Core APIs for deleting revisions, spam comments, and unused terms (expanding on `wp_defer_term_counting()` and `wp_defer_comment_counting()`).

### Current WP-CLI Work-Around
- `entity-command/src/WP_CLI/CommandWithDBObject.php` enables `wp_defer_comment_counting( true )` during `_delete()` and multi-item `_update()` batches with a shutdown flush guard (without wrapping hook-firing WordPress CRUD calls in unsafe cross-item SQL transactions).
- `search-replace-command/src/Search_Replace_Command.php` wraps its **raw SQL** (hook-free, cache-free) chunked `$wpdb->update()` loop in bounded MySQL transactions (`<= 256 KiB` per row, `<= 2 MiB` per batch) only when `mysqli` is active and `SELECT @@autocommit = 1`, tracking `$wpdb->dbh->thread_id` and rolling back + replaying uncommitted rows in autocommit mode on any error, deadlock, reconnect, or `COMMIT` failure.

---

## 6. Admin Session Token DB Writes in CLI Admin Context (Already Solvable Without a Core Patch)

### Measurement
- `WP_CLI\Context\Admin::log_in_as_admin_user()` previously called `WP_Session_Tokens::get_instance( $id )->create()` on `plugins_loaded` and `$manager->destroy( $token )` on `shutdown` against the default `WP_User_Meta_Session_Tokens` store — causing **2 unbatched `wp_usermeta` writes (~6–8 ms)** on every cold admin-context CLI boot.

### Resolution (No Core Patch Required)
- WordPress Core already provides the `session_token_manager` filter in `wp-includes/class-wp-session-tokens.php`.
- `wp-cli/php/WP_CLI/Context/Admin.php` now registers `WP_CLI\Context\EphemeralSessionTokens` via `session_token_manager` when the default `WP_User_Meta_Session_Tokens` manager is active, storing WP-CLI's synthetic admin token purely in memory (zero DB writes, zero leftover session rows, and valid `wp_validate_auth_cookie()` in both cold runs and forked worker children).
