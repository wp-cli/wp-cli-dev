# WordPress Core Bottlenecks: Suggested Patches & Work-Arounds

During profiling of the 10 common WP-CLI site-administrator scenarios (PHP 8.5.4, MySQL 8.4.13 with default `innodb_flush_log_at_trx_commit=1` and `sync_binlog=1`, WordPress 7.x-alpha), we measured where cold-start and per-command wall time is spent inside WordPress Core itself. Because our optimization work was strictly constrained to WP-CLI packages, WordPress Core was left unmodified — below are the Core bottlenecks worth addressing upstream, together with concrete patch sketches and immediate work-arounds.

---

## 1. Eager Loading of 533+ PHP Files in `wp-settings.php` (No Autoloader)

### Measurement
- A single cold WordPress load (`wp-settings.php`) parses and executes **533 PHP files** unconditionally (plus **29 additional files** in `wp-admin/includes/admin.php` under `Context::ADMIN`).
- **Uncached (default PHP CLI with `opcache.enable_cli=Off`)**: ~150 ms per invocation (~104 ms before `muplugins_loaded`, ~36 ms through `init`/`wp_loaded`, plus ~18 ms for `wp-admin/admin.php`).
- **With OPcache file cache (`opcache.file_cache_only=1`)**: drops to ~37 ms (~3.5x faster), but still executes top-level procedural code and class definitions on every cold CLI boot.

### Suggested Core Patch
- Introduce a core classmap autoloader (generated at build time for `wp-includes/` classes such as `WP_REST_*`, `WP_Block_*`, `WP_HTML_*`, `WP_Theme_JSON*`, `WP_Interactivity_API*`, `WP_Font_*`, `WP_Sitemaps*`, `WP_Customize_*`, `WP_Navigation_*`, and `WP_Widget_*`) so classes unused during a CLI command are never loaded or compiled.
- Similarly, defer loading unused `wp-admin/includes/*.php` files in `wp-admin/includes/admin.php` when `wp_doing_cli()` / `defined( 'WP_CLI' ) && WP_CLI` is true.

### Current WP-CLI Work-Around
- Enabled PHP OPcache CLI file-based bytecode caching (`opcache.enable_cli=1`, `opcache.file_cache_only=1`, `opcache.validate_timestamps=1`, `opcache.revalidate_freq=0`) in `wp-cli/bin/wp` and `wp-cli-bundle/utils/make-phar.php`.
- Added a transparent copy-on-write fork worker (`WP_CLI\Worker\Server` / `Protocol`) that amortizes WordPress bootstrap across consecutive CLI invocations on the same site.

---

## 2. Frontend & Block Editor `init` Registration Executing in CLI

### Measurement
Profiling `do_action( 'init' )` during a CLI command showed **~10.4 ms uncached (~7–8 ms even with OPcache)** spent registering browser/editor assets that CLI commands almost never touch:

| Hook callback on `init` | Measured cost | Purpose |
|---|---:|---|
| `register_core_block_style_handles()` | ~3.1 ms | Registers CSS handles for all core Gutenberg blocks |
| `register_block_core_legacy_widget()` / core block registration | ~1.8 ms | Registers block editor metadata & scripts |
| `_register_theme_block_patterns()` | ~0.7 ms | Scans active theme `patterns/` directory |
| `_wp_register_default_icons()` | ~0.6 ms | Registers default UI SVG icon collection |
| `wp_widgets_init()` / `WP_Block_Supports::init()` / default scripts & styles | ~1.5–4.0 ms | Frontend & Customizer widget/script registries |

### Suggested Core Patch
Make block-style, pattern, icon, and script/style registration lazy (initialize on first query to `WP_Block_Type_Registry::get_all_registered()`, `WP_Block_Patterns_Registry`, `WP_Scripts`, etc.) OR add a core filter allowing CLI runtimes to defer non-essential UI registries:

```php
// wp-includes/default-filters.php (conceptual patch)
if ( ! defined( 'WP_CLI' ) || ! WP_CLI || apply_filters( 'wp_register_core_block_assets_in_cli', false ) ) {
	add_action( 'init', 'register_core_block_style_handles', 9 );
	add_action( 'init', '_register_theme_block_patterns' );
	add_action( 'init', '_wp_register_default_icons' );
}
```
*(Commands that inspect blocks, icons, or block patterns — e.g. `wp post block`, `wp icon` — could opt in explicitly or trigger lazy initialization on demand.)*

### Work-Around for Site Administrators
For high-frequency automation on sites whose CLI scripts do not inspect block patterns or icons, an `mu-plugin` guarded by `if ( defined( 'WP_CLI' ) && WP_CLI )` can unhook `_register_theme_block_patterns` and `register_core_block_style_handles` on `muplugins_loaded` (note: WP-CLI already unhooks `_register_theme_block_patterns` when `--skip-themes` is passed).

---

## 3. `_wp_cron()` Firing Synchronous Loopback HTTP Requests on CLI `shutdown`

### Measurement
- In WordPress 6.9+ / 7.x, `wp_cron()` registers `_wp_cron()` on `shutdown`, which invokes `spawn_cron()` -> `wp_remote_post( site_url( 'wp-cron.php' ) )` whenever any scheduled event is due.
- Under CLI invocations where a local web server is not listening or slow, this adds **500–1,000 ms** of blocking network timeout per CLI command (even for read-only commands like `wp option get`!).

### Suggested Core Patch
Skip automatic web pseudo-cron in CLI SAPI inside `wp-includes/cron.php`:

```php
// wp-includes/cron.php
function wp_cron() {
	// Never spawn web loopback pseudo-cron during CLI execution.
	if ( 'cli' === PHP_SAPI || ( defined( 'WP_CLI' ) && WP_CLI ) ) {
		return false;
	}
	...
}
```
*(Explicit `wp cron event run` calls `spawn_cron()` / runs hooks directly, and `wp cron test` inspects `DISABLE_WP_CRON` directly, so neither is affected.)*

### Current WP-CLI Work-Around
- `wp-cli/php/WP_CLI/Runner.php` unconditionally calls `remove_action( 'init', 'wp_cron' );` on `muplugins_loaded` for all CLI invocations (previously this was only done when `ALTERNATE_WP_CRON` was defined).

---

## 4. Automatic Update Checks Firing During CLI Admin Context (`admin_init` / `load-*.php`)

### Measurement
- WP-CLI's `Context\Auto` boots `wp plugin` and `wp theme` commands in `Context::ADMIN` (`$pagenow = 'plugins.php'` / `'themes.php'`).
- WordPress Core's `wp-includes/update.php` hooks `_maybe_update_core`, `_maybe_update_plugins`, `_maybe_update_themes` onto `admin_init` and `wp_update_plugins`/`wp_update_themes` onto `load-plugins.php`/`load-themes.php`.
- Whenever the update transient is absent or expired, this fires **3–4 synchronous HTTPS requests to `api.wordpress.org` (~400–1,000+ ms)** even during read-only listings (`wp plugin list --field=name`) or when `--skip-update-check` is passed!

### Suggested Core Patch
Guard automatic page-load update hooks in `wp-includes/update.php` when running under `WP_CLI` (since CLI commands like `wp plugin list --fields=name,update`, `wp plugin check-update`, and `wp plugin update` call `wp_update_plugins()`/`wp_update_themes()` explicitly when needed):

```php
// wp-includes/update.php
if ( ( ! is_main_site() && ! is_network_admin() ) || wp_doing_ajax() || ( defined( 'WP_CLI' ) && WP_CLI ) ) {
	return;
}
```

### Current WP-CLI Work-Around
- `wp-cli/php/WP_CLI/Context/Admin.php` unhooks `_maybe_update_*` and `load-{plugins,themes,update,update-core}.php` callbacks on `admin_init` at `PHP_INT_MIN`.
- `extension-command/src/WP_CLI/CommandWithUpgrade.php` checks `needs_update_check()` so `_list()` skips `delete_site_transient` + `wp_update_plugins()`/`wp_update_themes()` when requested fields and filters do not depend on update metadata.

---

## 5. Unbatched Multi-Query InnoDB Writes in Core CRUD APIs

### Measurement
Under standard production MySQL 8.4 durability settings (`innodb_flush_log_at_trx_commit=1`, `sync_binlog=1`), every autocommit `INSERT`/`UPDATE`/`DELETE` incurs a **~2.5–3.8 ms disk fsync**. Core CRUD functions issue multiple independent write statements per single entity operation:

| Core API call | Total queries | Separate fsynced writes | Measured time (autocommit) | Measured time (1 transaction) |
|---|---:|---:|---:|---:|
| `wp_update_post()` (draft -> publish) | 38 | 6 (`wp_posts`, `wp_term_taxonomy`, 2× `wp_postmeta`, revision `INSERT`, revision `guid` `UPDATE`) | ~32.1 ms | ~10–13 ms |
| `wp_delete_post( $id, true )` | 22 | 3+ (`wp_term_relationships`, `wp_postmeta`, `wp_posts`) | ~13.3 ms | ~3–5 ms |
| `wp_set_object_terms()` | 7 | 2 (`wp_term_relationships`, `wp_term_taxonomy` count) | ~6.1 ms | ~2.5 ms |
| `wp_delete_comment( $id, true )` (×20) | ~120 | 40+ | ~120 ms | ~10 ms |
| `wp_delete_term()` (×5) | ~35 | 15+ | ~50 ms | ~8 ms |

### Suggested Core Patch
- Add savepoint-aware transaction helpers to `wpdb` (`$wpdb->begin_transaction()`, `$wpdb->commit()`, `$wpdb->rollback()`) so compound Core mutations (`wp_insert_post`, `wp_delete_post`, `wp_set_object_terms`, `wp_delete_term`, `wp_delete_comment`) can execute atomically with a single InnoDB log flush (also improving crash consistency between `wp_posts`, `wp_postmeta`, and `wp_term_relationships`!).
- Provide bulk variants (or `wp_defer_term_counting()` / `wp_defer_comment_counting()`-style batching) for deleting/updating post revisions, spam comments, and taxonomy assignments.

### Current WP-CLI Work-Around
- Wrapped batch and multi-query mutations in chunked `START TRANSACTION` / `COMMIT` blocks (when `$wpdb->dbh instanceof \mysqli`) across:
  - `entity-command/src/WP_CLI/CommandWithDBObject.php` (`_update`, `_delete`, plus `wp_defer_comment_counting`)
  - `entity-command/src/WP_CLI/CommandWithTerms.php` (`add`, `set`, `remove`)
  - `entity-command/src/Term_Command.php` (`delete`)
  - `search-replace-command/src/Search_Replace_Command.php` (chunked updates + inline column fetching eliminating N+1 `SELECT`s)

---

## 6. Ephemeral Admin Auth Without `wp_usermeta` Session Token Writes

### Measurement
- `WP_CLI\Context\Admin::log_in_as_admin_user()` calls `WP_Session_Tokens::get_instance( $id )->create()` on `plugins_loaded` and `$manager->destroy( $token )` on `shutdown` — causing **2 unbatched `wp_usermeta` writes (~6–8 ms)** on every cold admin-context CLI command.

### Suggested Core Patch
Allow a memory-only session token manager filter for CLI processes (e.g. `WP_Session_Tokens` checking a core-bundled in-memory `WP_CLI_Session_Tokens` or short-circuit filter on `session_token_manager` when `WP_CLI` is active) so `wp_validate_auth_cookie()` succeeds for the lifetime of the CLI process with zero database writes to `wp_usermeta`.

### Current WP-CLI Work-Around
- The resident `admin` context fork worker authenticates once at boot instead of repeating `create()` + `destroy()` on every subsequent `wp plugin` / `wp theme` command.
