# Changelog

## [1.0.0] - 2026-07-12

### Added
- Generic SSH+WP-CLI deploy script (`templates/deploy-ssh.sh`)
  - Push (local → remote) and pull (remote → local) modes
  - Auto-detect Docker / WP-CLI / PHP / webroot on remote
  - Pre-deploy backup (push: remote; pull: local)
  - Dry-run mode (`WPSYNC_DRY_RUN=1`)
  - Non-interactive mode (`WPSYNC_NONINTERACTIVE=1`) for CI/CD
  - Secret file convention (`WPSYNC_PASSWORD_FILE`, `WPSYNC_SSH_KEY_FILE`)
  - Concurrency lockfile (`/tmp/wp-sync-<profile>.lock`)
- Profile-driven config (`~/.config/wpsync/<profile>.env`, chmod 600)
- Interactive prompts for missing required fields
- Auto-create profile on first run
- Post-import fixes (meta/option prefix rename, `wp_user_roles`, scrub `active_plugins`, drop orphan tables)
- Renamed variables: `WPSYNC_SITE_DESTINATION_URL` → `WPSYNC_SITE_REMOTE_URL`, `WPSYNC_SITE_SOURCE_URL` → `WPSYNC_SITE_LOCAL_URL`
- Multiple source URL variants via `WPSYNC_SITE_LOCAL_URLS`
- Elementor CSS regeneration post-import

### Optional
- FTP-only fallback (`templates/install.php`) for environments without SSH

### Acknowledgments
- Built for Blancos Roofing deploy workflow (Hostinger + Elementor Cloud mirror)