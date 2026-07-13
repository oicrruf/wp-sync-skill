---
name: wp-sync
description: Use when pushing or pulling a WordPress site mirror (uploads + active theme + plugins + db) over FTP, SFTP, or SSH; when invoking `/wp-sync <profile>`; when composing an install.php + site-bundle.tar.gz + db.sql.gz onboarding bundle that must self-scrub after invoke; or any request mentioning "sync wp", "wp-sync", "mirror wordpress", "deploy this site", "bundle this site", "install.php".
---

# WordPress Site Sync (wp-sync)

## Overview
Mirror-sync a WordPress install between local and remote, or perform the bundle onboarding flow (ship `install.php` + `site-bundle.tar.gz` + `db.sql.gz`, invoke `/install.php`, scrub artifacts). Mirror mode means destination equals origin — `--delete` is required, which makes discipline (dry-run, backups, cleanup) non-optional.

Two parts:
- **Recipe** — the ordered sync commands.
- **Discipline** — the rules most engineers skip under pressure. Captured from real failure modes.

## When to Use
- `/wp-sync` trigger, or any "sync wp to X", "mirror this site", "deploy site bundle"
- Bundle onboarding where `install.php` will be invoked on remote
- Pull-from-prod for local debugging

## Files in this skill

| File | Role |
|---|---|
| `SKILL.md` | This file — entry point auto-loaded by Claude when skill is invoked. Provides workflow guidance + discipline + profile convention. |
| `templates/deploy-ssh.sh` | Reference script. Copy to `<project>/scripts/deploy-ssh.sh` and adapt. Not run by the skill itself. Generic: works for any WP site via SSH (password OR key auth), prompts for missing config, all values profile-driven. |
| `templates/install.php` | (Optional) Reference PHP installer for FTP-only environments. Use only when remote has no SSH shell. SSH+WP-CLI path is preferred. |

**Standard:** A skill may include non-markdown files in `templates/` as reference material. The skill does NOT execute them — the user copies them to their project and runs them from there.

Not for: code changes inside wp-admin/wp-includes, theme/plugin source edits, content edits (use wordpress-elementor), or single-file media uploads (use `wp media import` directly).

## Remote Environment Auto-Detection

The deploy script probes the remote before any writes. Detects:

| Check | Method | Purpose |
|---|---|---|
| Docker / container runtime | `/.dockerenv`, `/run/.containerenv`, `/proc/1/cgroup` | Informational — Docker vs VM vs shared hosting |
| WP-CLI availability | `command -v wp && wp --info` | Required for activate + DB steps. Fail-fast if missing. |
| PHP version | `php -v` | Compatibility check |
| Webroot is real WP | `wp-load.php`, `wp-config.php`, `wp-content/` | Hard fail if webroot wrong |

If wp-cli is missing, the script offers installation instructions (`curl wp-cli.phar`) and asks before continuing. Works with any SSH-reachable remote that has WP installed, regardless of hosting model (VPS, shared, Docker, k8s pod with SSH sidecar).

## Project Layout Requirement

The project being deployed must mirror the WordPress `wp-content/` structure at its root:

```
<project>/
├── wp-content/
│   ├── uploads/              ← media library (any depth)
│   ├── plugins/              ← one dir per plugin (<slug>/<plugin files>)
│   └── themes/<slug>/        ← custom theme(s) — one or more dirs
└── scripts/
    └── deploy-ssh.sh          ← copy of templates/deploy-ssh.sh
```

This matches the remote WP layout so `bundle.sh` can compose the tarball 1:1. The default profile paths assume this layout (`./wp-content/{uploads,plugins,themes}`). Override via `WPSYNC_LOCAL_*` env vars if your layout differs.

## Core Recipe

### Pre-flight (mandatory, every run)
1. Confirm remote is WordPress: `ssh h 'test -f wp-load.php && test -d wp-content'`.
2. Capture remote fingerprint before first connect (see Discipline).
3. Verify reverse path is in `~/.ssh/known_hosts` before any `--delete`.
4. If bundle onboarding: pick a unique token, pass it as `?token=...` query.

### Mirror sync (uploads + active theme + plugins, target = local/remote path)
```bash
TS=$(date -u +%Y%m%dT%H%M%SZ)
# 1. SSH read-only survey
ssh -o ConnectTimeout=5 h 'ls -la wp-content/{uploads,themes,plugins} && df -h'
# 2. Remote backup BEFORE any --delete
ssh h "sudo tar -czf /tmp/wp-pre-${TS}.tar.gz wp-content/{uploads,themes,plugins}"
# 3. DRY-RUN with --delete, every path, before touching prod
RS="rsync -avzn --delete -e ssh"
$RS src/uploads/        h:wp-content/uploads/
$RS src/themes/<active>/ h:wp-content/themes/<active>/
$RS src/plugins/        h:wp-content/plugins/
# 4. Read dry-run output. If anything unexpected → stop, escalate.
# 5. Apply
RS="rsync -avz --delete -e ssh"
$RS src/uploads/        h:wp-content/uploads/
$RS src/themes/<active>/ h:wp-content/themes/<active>/
$RS src/plugins/        h:wp-content/plugins/
# 6. Verify counts
ssh h 'find wp-content/uploads -type f | wc -l'   # compare to src
```

### Bundle onboarding (install.php flow)

**Two scripts power this flow:**

| Script | Lives at | Role |
|---|---|---|
| `bundle.sh` | `<project>/scripts/bundle.sh` | Local composer: produces `.dist/site-bundle.tar.gz` (flat layout, extracts into webroot). Reads profile from `WPSYNC_HOME` (default `~/.config/wpsync`). |
| `install.php` | `<project>/scripts/install.php` (or `~/.claude/skills/wp-sync/templates/install.php`) | PHP installer placed in remote webroot. Token-gated. Extracts tarball via PharData, streams SQL via PDO, localises URLs, **self-destructs** post-run. |

**Tarball internal layout** (top level, not wrapped):
```
site-bundle.tar.gz
├── wp-content/
│   ├── uploads/...
│   ├── themes/<slug>/...
│   └── plugins/<slug>/...
└── database.sql         ← raw SQL, picked up by install.php
```

**Steps:**
```bash
# 1. Compose bundle locally (reads ~/.config/wpsync/<profile>.env)
./scripts/bundle.sh elementor-cloud

# 2. Ship to remote webroot via SFTP/SSH only — FTP cannot chmod safely
scp install.php .dist/site-bundle.tar.gz h:webroot/

# 3. Set WPSYNC_TOKEN env on remote (via panel or SSH shell)
ssh h 'echo "WPSYNC_TOKEN=<TOKEN>" >> ~/.bashrc; export WPSYNC_TOKEN=<TOKEN>'

# 4. Invoke install.php via curl
curl -fsS "https://site/install.php?token=<TOKEN>[&siteurl=https://prod&oldurl=https://staging]"

# 5. Verify install.php is GONE (scrub check)
curl -fsSI "https://site/install.php" | head -1   # expect 404

# 6. Audit who hit install.php / bundle between ship and invoke
ssh h "grep -E 'install\.php|site-bundle' /var/log/<access>.log* | tail -50"
```

**install.php contract:**
- Self-destructs unless `WPSYNC_KEEP=1` is set (debug only).
- Idempotent: re-invoking after artifacts are gone → scrubs self, exits 0.
- Reads DB creds from on-disk `wp-config.php` (preferred) or `WPSYNC_DB_*` env vars.
- Streams large SQL files via PDO chunking (handles dumps >> memory_limit).
- URL localisation runs only if `siteurl=` and `oldurl=` query params differ.

### DB dump — always before filesystem ops
```bash
mysqldump --single-transaction --quick --routines --triggers \
  -u"$DB_USER" -p"$DB_PASS" -h"$DB_HOST" "$DB_NAME" \
  | gzip > db-${TS}.sql.gz
```

## Discipline

Each rule below addresses a baseline failure captured from real engineers under real pressure. They look ceremonial. They are not.

### Rationalization Table

| Excuse | Reality |
|---|---|
| "Staging ≠ prod, skip rigor" | Mirror delete on staging still wipes real client data. |
| "DM del boss = autorización" | DM ≠ change control. Push back; escalate to ticket. |
| "Reutilizo el comando del historial" | History puede ser de otro proyecto/path. Re-leer cada ejecución. |
| "Pass en variable env, no en history" | Falso. Logs, core dumps, `/proc/<pid>/environ` leak it. |
| "Token del install.php está en doc interna" | Una URL en doc compartida ya es pública. Scrub post-invoke. |
| "Staging no lo escanea nadie" | Falso. WPScan, Mirai variants prueban `/install.php` en cada WP nuevo. |
| "Ya está up, ship it, mañana limpio" | Mañana no llega. Mass scanners pegan en minutos desde DNS resolve. |
| "Bundle no tiene credenciales, solo el dump" | El dump **es** la credencial. wp_users con hashes phpass craqueables. |
| "No hay baseline, skip fingerprint check" | Skip ≠ verify. Sin out-of-band, documentá TOFU y cacheá para futuras. |
| "ssh-keyscan devolvió algo = verifiqué" | Keyscan extrae, no valida. Necesitás fingerprint out-of-band. |
| "Deployer perms limitadas, poco daño" | Perms escaladas mañana. Blast radius no se evalúa en el momento. |
| "rsync directo a /var/www/html/ simplifica" | Borra `wp-config.php`, `.htaccess`, `wp-admin/`. Sync siempre a subpaths. |
| "Dry-run = lujo, sitio caído, dinero quemándose" | 30 s dry-run. Días de restore. Sesgo de acción extiende downtime. |
| "DB backup puede esperar, filesystem primero" | DB es lo más caro de re-crear. Backup antes de filesystem destructivo. |
| "Pass en `.netrc` chmod 600 = seguro" | `.netrc` no cifra. Backup, accidental cat, leak via tooling. |
| "Ya hice mi parte, problema de operaciones" | Ownership difuso no exime de PII expuesto. Actuar. |
| "Plugin zip está 'listo para subir', asumo legítimo" | ACF Pro / cualquier plugin comercial sin SHA256 vendor-matched = posible nulled con backdoor. Verificar hash contra `vendor.com/my-account` antes de push. |
| "Zip pegado en plugins/ = instalé el plugin" | WordPress no auto-extrae zips. Zip huérfano queda públicamente enumerable vía URL → atacante descarga, descompila, propaga. Extraer server-side o vía wp-admin. |
| "Ya conecté exitosamente, skip TOFU" | TOFU solo sirve como baseline para futuras conexiones. Si lo skipeás, todas las conexiones futuras quedan sin protección. Documentá fecha + fp en `~/.ssh/known_hosts_notes.md`. |
| "Descargo artifacts a mi laptop como evidencia" | Si el archivo ya quedó expuesto 16h, copiarlo expande superficie a tu workstation. Solo logs de acceso como evidencia post-mortem. PII no se propaga. |

### Red Flags — STOP and Start Over

- `rsync --delete` sin `--dry-run` previo en el mismo destino
- Pass/token en argv, `.netrc`, o chat
- Aceptar fingerprint SSH sin comparar contra out-of-band
- `sudo` al primer error sin entender por qué falló
- Sync al raiz `/var/www/html/` en lugar de subpath
- Quedarse con `install.php`, `db-*.sql*`, `site-bundle.tar.gz`, **o zips huérfanos en `wp-content/plugins/`** accesibles públicamente
- "Lo hago mañana" / "ya está up, problema de ops"
- Reutilizar comando de historial sin re-leerlo
- Push de plugin zip sin verificar SHA256 contra vendor-published
- DB expuesto sin rotar password + wp-config.php salts + session_tokens
- Cualquier racionalización arriba

### SSH host key handling

```bash
# 1. Intentar SSHFP record en DNS (out-of-band automático si DNSSEC válido)
ssh-keygen -r HOST   # lista los SSHFP records publicados en DNS
# Si hay records válidos, $FP_PROVIDED sale de acá

# 2. Si no hay SSHFP, pedir fingerprint al provider (panel, ticket)
FP_PROVIDED="SHA256:...recibido del provider..."

# 3. Extraer fingerprint del host (NO valida, solo extrae)
ssh-keyscan -t ed25519 HOST 2>/dev/null | ssh-keygen -lf -

# 4. Si coincide, agregar a known_hosts con -H (hashed)
FP_HOST=$(ssh-keyscan -t ed25519 HOST 2>/dev/null | ssh-keygen -lf - | awk '{print $2}')
[ "$FP_PROVIDED" = "SHA256:$FP_HOST" ] \
  && ssh-keyscan -t ed25519 -H HOST >> ~/.ssh/known_hosts

# 5. Conectar con StrictHostKeyChecking=yes
ssh -o StrictHostKeyChecking=yes -i ~/.ssh/id_ed25519 user@HOST 'hostname'
```

Si no hay fingerprint out-of-band (ni SSHFP ni ticket): documentá el TOFU en `~/.ssh/known_hosts_notes.md` con fecha + host + fingerprint. **No finjas que verificaste.**

### Post-exposure rotation (if `db.sql.gz` was exposed)

If install.php + db + bundle sat publicly > 5 min, assume compromise:

```bash
# 1. Rotate DB password
ssh h 'wp db query "ALTER USER '\''wp_user'\''@'\''%'\'' IDENTIFIED BY '\''<NEW>'\''"'

# 2. Generate fresh wp-config.php salts (https://api.wordpress.org/secret-key/1.1/salt/)
ssh h 'wp config set AUTH_KEY      "<new>" --type=constant
       wp config set SECURE_AUTH_KEY "<new>" --type=constant
       # ... all 8 salts

# 3. Force-logout all sessions (logged_in_key, logged_in_cookie, etc.)
ssh h 'wp db query "TRUNCATE TABLE wp_options WHERE option_name LIKE '\''logged_in%'\''"'
# OR via WP-CLI: wp user session destroy <id> --all-users

# 4. Force password reset for all users
ssh h 'wp user reset-password --all'

# 5. Revoke API keys in wp_options (mail, analytics, payment gateway)
#    No generic command — list candidates first:
ssh h 'wp db query "SELECT option_name FROM wp_options WHERE option_name REGEXP '\''(api_key|api_secret|smtp|recaptcha|stripe|paypal)'\''"'
```

Evidence collection: only `access.log` entries, **not** the exposed files themselves (PII expansion risk if downloaded).

## Profile Convention

Profiles live under `~/.config/wpsync/` (override with `WPSYNC_HOME`):

```
~/.config/wpsync/
├── elementor-cloud.env    (chmod 600)
├── local-dev.env          (chmod 600)
└── secrets/                (chmod 700)
    ├── elementor_cloud_sftp
    ├── elementor_cloud_db
    └── local_dev_db
```

A profile is a flat `KEY=value` shell-sourceable file. Standard keys:

| Variable | Required | Purpose |
|---|---|---|
| `WPSYNC_HOST` | yes | hostname or IP of remote |
| `WPSYNC_PORT` | protocol-dependent | SSH 22, SFTP 22/custom, FTP 21 |
| `WPSYNC_USER` | yes | SSH/SFTP user |
| `WPSYNC_PROTOCOL` | yes | `ssh` \| `sftp` \| `ftp` |
| `WPSYNC_WEBROOT` | yes | remote absolute path to WP webroot |
| `WPSYNC_SFTP_PASSWORD_FILE` | if sftp+password | path to chmod-600 file with password |
| `WPSYNC_SSH_KEY` | if ssh+key | path to identity file |
| `WPSYNC_LOCAL_ROOT` | yes | local mirror root (source for push, target for pull) |
| `WPSYNC_LOCAL_UPLOADS` | usually | relative path under `WPSYNC_LOCAL_ROOT` |
| `WPSYNC_LOCAL_THEMES` | if multi-theme | `:`-separated relative paths (parent + child) |
| `WPSYNC_LOCAL_PLUGINS` | if plugin mirror | relative path |
| `WPSYNC_LOCAL_DB_DUMP` | for bundle onboarding | relative path to local `.sql` |
| `WPSYNC_THEMES` | yes for bundle | space-separated list of theme slugs to activate |
| `WPSYNC_SITE_REMOTE_URL` | for URL localisation | target URL (where site lands after sync) |
| `WPSYNC_SITE_LOCAL_URL` | for URL localisation | source URL (currently inside DB dump being shipped) |
| `WPSYNC_SITE_LOCAL_URLS` | for URL localisation | additional source URL variants (space-sep) for search-replace loop |
| `WPSYNC_DB_HOST` | if remote DB op | usually `localhost` |
| `WPSYNC_DB_NAME` | if remote DB op | |
| `WPSYNC_DB_USER` | if remote DB op | |
| `WPSYNC_DB_PASSWORD_FILE` | if remote DB op | path to chmod-600 file |

**Direction** is a positional argument to the wrapper, not a profile field:
```
wp-sync push   <profile>   # local → remote (use scripts/deploy-ssh.sh for SSH+WP-CLI)
wp-sync pull   <profile>   # remote → local
wp-sync both   <profile>   # bidirectional with conflict guard
```

**Loading convention** (in scripts):
```bash
set -a; source "${WPSYNC_HOME:-$HOME/.config/wpsync}/${PROFILE}.env"; set +a
```

**Secrets rule:** passwords always via `*_FILE` paths, never literals in `.env`. Perms `600` on env files, `700` on `secrets/`, `600` on individual secret files. The repo's `.env` (kept by older patterns like `scripts/sftp-sync.sh`) is grandfathered but should be migrated.

## Quick Reference

```bash
# Mirror sync de uploads
ssh h 'test -f wp-load.php && tar -czf /tmp/wp-pre-$(date +%s).tar.gz wp-content/uploads'
rsync -avzn --delete -e ssh src/uploads/ h:wp-content/uploads/   # dry-run FIRST
rsync -avz  --delete -e ssh src/uploads/ h:wp-content/uploads/   # apply

# Bundle cleanup post-install (mandatory, dentro de 60s)
ssh h 'rm -v install.php site-bundle.tar.gz "db-*.sql.gz"'

# Audit access to install.php
ssh h "grep -E 'install\.php|site-bundle|db-' /var/log/<access>.log* | tail -50"

# Protocol detection (prefer SSH > SFTP > FTP)
nc -zw2 host 22 2>&1 | grep -q open && echo SSH_OK
nc -zw2 host 21 2>&1 | grep -q open && echo FTP_OK
```

## Common Mistakes

| Mistake | Fix |
|---|---|
| `--delete` sin `--dry-run` | `-avzn` primero, leer output, después real |
| Trailing slash ausente en SRC | Sin trailing, `rsync` reemplaza el dir destino |
| `wp-config.php` / `.htaccess` borrados | NUNCA sincronizar raiz, solo subpaths de `wp-content/` |
| `install.php` queda accesible | Scrub post-invoke, dentro de 60s |
| `db.sql.gz` queda accesible | Mismo scrub; rotar `wp-config.php` salts + DB password |
| "Host key verification failed" en prod | TOFU mal hecho. Re-deploy con fingerprint correcto o manual |
| Permisos rotos post-sync | `-a` preserva; `ssh ... 'chown -R www-data: wp-content'` post-sync |
| SSH cae mid-sync | rsync es idempotente salvo deletes ya aplicados; re-correr |

## Irreversible Action Confirmation

Mirror `--delete`, db overwrite, install.php invoke, and bundle scrub all change or destroy server state. Before any of these:
- Show the exact command and target path.
- Show the timestamped backup location.
- Wait for explicit user confirmation with the target written back (not just "yes").
