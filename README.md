# wp-sync — WordPress deploy skill for Claude Code

Mirror or deploy any WordPress site via SSH + WP-CLI with a single command.

## What it does

`/wp-sync` triggers a generic, profile-driven deploy flow:

1. **Probes remote** — detects Docker / WP-CLI / PHP / webroot
2. **Backs up** destination (`wp-content/` + DB) before any change
3. **Composes bundle** locally (`./wp-content/{uploads,plugins,themes}`)
4. **Ships** via `scp` + extracts into webroot
5. **Activates** theme + plugins via WP-CLI
6. **Imports DB** (if dump provided) + URL search-replace
7. **Post-import fixes** — meta/option prefix rename, `wp_user_roles`, scrub `active_plugins`, drop orphan tables
8. **Verifies** via curl + reports HTTP code

Supports `push` (local → remote) and `pull` (remote → local) modes. SSH key OR password auth. Dry-run for safe preview.

## Install

```bash
git clone https://github.com/oicrruf/wp-sync-skill ~/.claude/skills/wp-sync
```

That's it. The skill becomes available as `/wp-sync` in any Claude Code session.

## Project layout required

```text
<your-project>/
├── wp-content/
│   ├── uploads/                ← media library
│   ├── plugins/<slug>/         ← plugin sources
│   └── themes/<slug>/          ← custom theme(s)
└── scripts/
    └── deploy-ssh.sh           ← copy from templates/deploy-ssh.sh
```

## Usage

```bash
# 1. Copy template to your project
mkdir -p ~/myproject/scripts
cp ~/.claude/skills/wp-sync/templates/deploy-ssh.sh ~/myproject/scripts/
chmod +x ~/myproject/scripts/deploy-ssh.sh

# 2. Run (prompts for missing config, auto-creates profile)
WPSYNC_PASSWORD='***' ~/myproject/scripts/deploy-ssh.sh push mysite

# Pull (mirror remote → local)
~/myproject/scripts/deploy-ssh.sh pull mysite

# Dry-run (print what would happen, no changes)
WPSYNC_DRY_RUN=1 ~/myproject/scripts/deploy-ssh.sh push mysite

# CI/CD non-interactive (fails fast if required fields missing)
WPSYNC_NONINTERACTIVE=1 \
  WPSYNC_PASSWORD_FILE=/run/secrets/wp-pass \
  ~/myproject/scripts/deploy-ssh.sh push prod
```

## Profile

Stored at `~/.config/wpsync/<profile>.env` (chmod 600). Auto-created on first run.

```bash
WPSYNC_HOST=example.com           # required
WPSYNC_PORT=22                    # default 22
WPSYNC_USER=wpuser                # required
WPSYNC_WEBROOT=/var/www/html      # required
WPSYNC_PASSWORD=plain             # OR
WPSYNC_PASSWORD_FILE=/path/file   # chmod 600 (preferred)
WPSYNC_SSH_KEY=/path/id_ed25519   # OR
WPSYNC_SSH_KEY_FILE=/path/key     # chmod 600
WPSYNC_LOCAL_ROOT=/path/project
WPSYNC_LOCAL_UPLOADS=./wp-content/uploads
WPSYNC_LOCAL_THEMES=./wp-content/themes
WPSYNC_LOCAL_PLUGINS=./wp-content/plugins
WPSYNC_LOCAL_DB_DUMP=./backups/db.sql
WPSYNC_THEMES="custom-theme hello-elementor"
WPSYNC_BROKEN_PLUGINS="bad-plugin other-broken"
WPSYNC_SITE_REMOTE_URL=https://example.com
WPSYNC_SITE_LOCAL_URL=http://staging.local:8080
WPSYNC_SITE_LOCAL_URLS="http://staging.local:8080 http://localhost:8080"
```

## Auth modes

| Method | Profile vars | Notes |
|---|---|---|
| SSH key | `WPSYNC_SSH_KEY` or `WPSYNC_SSH_KEY_FILE` | Preferred. Never on disk in argv. |
| Password | `WPSYNC_PASSWORD` or `WPSYNC_PASSWORD_FILE` | Used via SSH_ASKPASS tmpfile (chmod 600, trap'd on EXIT). |

## Requirements

| Where | Tools |
|---|---|
| Local | `bash 4+`, `ssh`, `scp`, `tar`, `rsync`, `git` (for install) |
| Remote | SSH server, WP-CLI 2+, PHP, MySQL/MariaDB |

## Files in this skill

| File | Role |
|---|---|
| `SKILL.md` | Entry point auto-loaded by Claude when skill is invoked. |
| `templates/deploy-ssh.sh` | Generic deploy script. Copy to your project, adapt via profile. |
| `templates/install.php` | (Optional) FTP-only fallback. Use only when remote has no SSH shell. |
| `LICENSE` | MIT. |
| `CHANGELOG.md` | Release notes. |

## Versioning

Semantic versioning. Tags: `vMAJOR.MINOR.PATCH`.

## License

MIT — see `LICENSE`.