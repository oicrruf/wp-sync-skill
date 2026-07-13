#!/usr/bin/env bash
# =====================================================================
# wp-sync — Generic WordPress deploy via SSH + WP-CLI (push or pull)
# =====================================================================
# Reusable for ANY WordPress site via SSH. Reads profile from
# ~/.config/wpsync/<profile>.env; prompts for missing required fields.
#
# Auth modes (auto-detected from profile env):
#   1. SSH key   — WPSYNC_SSH_KEY=/path/to/id_ed25519
#                 OR WPSYNC_SSH_KEY_FILE=/path/to/key (chmod 600 file)
#   2. Password   — WPSYNC_PASSWORD=plain
#                   OR WPSYNC_PASSWORD_FILE=/path/to/file (chmod 600)
#                   (via SSH_ASKPASS, never on disk in argv)
#
# Usage:
#   ./deploy-ssh.sh push [profile]              # local → remote (default)
#   ./deploy-ssh.sh pull [profile]              # remote → local
#   ./deploy-ssh.sh [profile]                   # defaults to push
#   WPSYNC_DRY_RUN=1 ./deploy-ssh.sh push mysite
#   WPSYNC_PASSWORD='***' ./deploy-ssh.sh push mysite
#
# Profile fields (all optional — prompted if missing; non-interactive fails fast):
#   Required:  WPSYNC_HOST  WPSYNC_PORT(22)  WPSYNC_USER  WPSYNC_WEBROOT
#   Auth:      WPSYNC_PASSWORD[_FILE]  OR  WPSYNC_SSH_KEY[_FILE]
#   Source:    WPSYNC_LOCAL_ROOT  WPSYNC_LOCAL_UPLOADS  WPSYNC_LOCAL_THEMES
#              WPSYNC_LOCAL_PLUGINS  WPSYNC_LOCAL_DB_DUMP
#   Target:    WPSYNC_THEMES  WPSYNC_SITE_REMOTE_URL
#              WPSYNC_SITE_LOCAL_URL(S)
#   Optional:  WPSYNC_BROKEN_PLUGINS  WPSYNC_DRY_RUN  WPSYNC_NONINTERACTIVE
#
# Project layout expected at WPSYNC_LOCAL_ROOT:
#   ./wp-content/uploads/   ./wp-content/plugins/<slug>/   ./wp-content/themes/<slug>/
# =====================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Mode + Profile ---------------------------------------------------
DIRECTION="${1:-push}"
[[ "$DIRECTION" == "push" || "$DIRECTION" == "pull" ]] || {
    echo "❌ first arg must be 'push' or 'pull' (got: $1)" >&2; exit 1; }
PROFILE="${2:-default}"
[[ "$DIRECTION" != "push" || "$1" == "push" ]] || PROFILE="$DIRECTION"  # backward compat
# Re-parse if first arg was profile (not direction)
if [[ "$DIRECTION" != "push" && "$DIRECTION" != "pull" ]]; then
    PROFILE="$DIRECTION"; DIRECTION="push"
fi

WPSYNC_HOME="${WPSYNC_HOME:-$HOME/.config/wpsync}"
PROFILE_FILE="$WPSYNC_HOME/${PROFILE}.env"
DRY_RUN="${WPSYNC_DRY_RUN:-0}"
NONINTERACTIVE="${WPSYNC_NONINTERACTIVE:-0}"

# --- Helpers ----------------------------------------------------------
RUN() {
    # RUN <cmd...> — executes OR echoes if DRY_RUN=1
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[DRY-RUN] $*"
    else
        "$@"
    fi
}

PROMPT() {
    # PROMPT <var> <question> [default] — only prompts in interactive TTY mode
    local var="$1" q="$2" default="${3:-}"
    [[ -n "${!var:-}" ]] && return
    if [[ "$NONINTERACTIVE" == "1" || ! -t 0 ]]; then
        # Non-interactive: leave empty (skip that step)
        printf -v "$var" '%s' ""
        export "$var"
        return
    fi
    local prompt_text="$q"
    [[ -n "$default" ]] && prompt_text="$q [$default]"
    read -r -p "$prompt_text: " val
    val="${val:-$default}"
    printf -v "$var" '%s' "$val"
    export "$var"
}

REQUIRED_PROMPT() {
    local var="$1" q="$2" default="${3:-}"
    if [[ "$NONINTERACTIVE" == "1" || ! -t 0 ]]; then
        if [[ -z "${!var:-}" ]]; then
            echo "❌ $var required in non-interactive mode. Set in profile." >&2
            exit 1
        fi
        return
    fi
    while [[ -z "${!var:-}" ]]; do
        read -r -p "$q${default:+ [$default]}: " val
        val="${val:-$default}"
        if [[ -z "$val" ]]; then echo "  (required)" >&2; continue; fi
        printf -v "$var" '%s' "$val"
        export "$var"
    done
}

# --- Load profile ----------------------------------------------------
if [[ ! -r "$PROFILE_FILE" ]]; then
    mkdir -p "$WPSYNC_HOME"
    touch "$PROFILE_FILE"
    chmod 600 "$PROFILE_FILE"
    echo "[wp-sync] created empty profile: $PROFILE_FILE"
fi

# shellcheck disable=SC1090
set -a; source "$PROFILE_FILE"; set +a

# Resolve secret-file vars → literal vars (priority: literal > _FILE)
[[ -z "${WPSYNC_PASSWORD:-}" && -n "${WPSYNC_PASSWORD_FILE:-}" ]] && \
    WPSYNC_PASSWORD="$(cat "$WPSYNC_PASSWORD_FILE" 2>/dev/null)"
[[ -z "${WPSYNC_SSH_KEY:-}" && -n "${WPSYNC_SSH_KEY_FILE:-}" ]] && \
    WPSYNC_SSH_KEY="$(cat "$WPSYNC_SSH_KEY_FILE" 2>/dev/null)"

echo "[wp-sync] mode: $DIRECTION  profile: $PROFILE  dry-run: $DRY_RUN"

# --- Prompt for missing required fields -------------------------------
echo "[wp-sync] required fields (Enter to keep current)"
REQUIRED_PROMPT WPSYNC_HOST  "  remote host (IP or hostname)"
PROMPT WPSYNC_PORT  "  SSH port" "22"
REQUIRED_PROMPT WPSYNC_USER  "  SSH user"
REQUIRED_PROMPT WPSYNC_WEBROOT "  remote WordPress webroot (absolute path)"

# --- Auth ------------------------------------------------------------
if [[ -z "${WPSYNC_SSH_KEY:-}" && -z "${WPSYNC_PASSWORD:-}" ]]; then
    if [[ "$NONINTERACTIVE" == "1" || ! -t 0 ]]; then
        echo "❌ need WPSYNC_PASSWORD or WPSYNC_SSH_KEY (or _FILE variant) in non-interactive mode" >&2
        exit 1
    fi
    echo
    echo "[wp-sync] auth method:"
    echo "  1) SSH key"
    echo "  2) Password"
    read -r -p "  choose [1/2]: " auth_choice
    case "${auth_choice:-1}" in
        1) REQUIRED_PROMPT WPSYNC_SSH_KEY "  path to SSH private key" ;;
        2) stty -echo 2>/dev/null || true
           REQUIRED_PROMPT WPSYNC_PASSWORD "  SSH password"
           stty echo 2>/dev/null || true ;;
        *) echo "❌ invalid choice" >&2; exit 1 ;;
    esac
fi

# --- Optional source paths (push mode) -------------------------------
echo
echo "[wp-sync] source paths (Enter for default ./wp-content/ layout)"
if [[ "$DIRECTION" == "push" ]]; then
    PROMPT WPSYNC_LOCAL_ROOT       "  local project root" "$PWD"
    PROMPT WPSYNC_LOCAL_UPLOADS    "  uploads dir"   "./wp-content/uploads"
    PROMPT WPSYNC_LOCAL_THEMES     "  themes dir(s)" "./wp-content/themes"
    PROMPT WPSYNC_LOCAL_PLUGINS    "  plugins dir"   "./wp-content/plugins"
    PROMPT WPSYNC_LOCAL_DB_DUMP    "  local DB dump (.sql, relative)" ""
    PROMPT WPSYNC_SITE_LOCAL_URL   "  source URL (in dump)" ""
    PROMPT WPSYNC_SITE_LOCAL_URLS  "  additional source URL variants (space-sep)" ""
else
    PROMPT WPSYNC_LOCAL_ROOT       "  local project root (pull target)" "$PWD"
    PROMPT WPSYNC_LOCAL_UPLOADS    "  uploads dir (local pull target)" "./wp-content/uploads"
    PROMPT WPSYNC_LOCAL_THEMES     "  themes dir (local pull target)" "./wp-content/themes"
    PROMPT WPSYNC_LOCAL_PLUGINS    "  plugins dir (local pull target)" "./wp-content/plugins"
fi
PROMPT WPSYNC_THEMES              "  theme slugs to activate (space-sep)" ""
PROMPT WPSYNC_SITE_REMOTE_URL     "  remote site URL (https://...)" ""
PROMPT WPSYNC_BROKEN_PLUGINS      "  broken plugins to quarantine (space-sep)" ""

# --- Lockfile (prevent concurrent deploys to same profile) -----------
LOCK="/tmp/wp-sync-${PROFILE}.lock"
if [[ -e "$LOCK" ]] && [[ "$DRY_RUN" != "1" ]]; then
    OTHER_PID=$(cat "$LOCK" 2>/dev/null)
    if kill -0 "$OTHER_PID" 2>/dev/null; then
        echo "❌ another deploy for profile '$PROFILE' running (pid $OTHER_PID)" >&2
        echo "   remove $LOCK if stale" >&2; exit 1
    fi
fi
echo $$ > "$LOCK"
trap 'rm -f "$LOCK" "$ASKPASS"' EXIT

# --- Save profile ----------------------------------------------------
{
    echo "# wp-sync profile — last edited $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "WPSYNC_HOST=$WPSYNC_HOST"
    echo "WPSYNC_PORT=$WPSYNC_PORT"
    echo "WPSYNC_USER=$WPSYNC_USER"
    echo "WPSYNC_WEBROOT=$WPSYNC_WEBROOT"
    [[ -n "${WPSYNC_SSH_KEY:-}" ]] && echo "WPSYNC_SSH_KEY=$WPSYNC_SSH_KEY"
    [[ -n "${WPSYNC_SSH_KEY_FILE:-}" ]] && echo "WPSYNC_SSH_KEY_FILE=$WPSYNC_SSH_KEY_FILE"
    [[ -n "${WPSYNC_PASSWORD:-}" ]] && echo "WPSYNC_PASSWORD=$WPSYNC_PASSWORD"
    [[ -n "${WPSYNC_PASSWORD_FILE:-}" ]] && echo "WPSYNC_PASSWORD_FILE=$WPSYNC_PASSWORD_FILE"
    echo "WPSYNC_LOCAL_ROOT=${WPSYNC_LOCAL_ROOT:-$PWD}"
    [[ -n "${WPSYNC_LOCAL_UPLOADS:-}" ]] && echo "WPSYNC_LOCAL_UPLOADS=$WPSYNC_LOCAL_UPLOADS"
    [[ -n "${WPSYNC_LOCAL_THEMES:-}" ]] && echo "WPSYNC_LOCAL_THEMES=$WPSYNC_LOCAL_THEMES"
    [[ -n "${WPSYNC_LOCAL_PLUGINS:-}" ]] && echo "WPSYNC_LOCAL_PLUGINS=$WPSYNC_LOCAL_PLUGINS"
    [[ -n "${WPSYNC_LOCAL_DB_DUMP:-}" ]] && echo "WPSYNC_LOCAL_DB_DUMP=$WPSYNC_LOCAL_DB_DUMP"
    [[ -n "${WPSYNC_THEMES:-}" ]] && echo "WPSYNC_THEMES=\"$WPSYNC_THEMES\""
    [[ -n "${WPSYNC_SITE_REMOTE_URL:-}" ]] && echo "WPSYNC_SITE_REMOTE_URL=$WPSYNC_SITE_REMOTE_URL"
    [[ -n "${WPSYNC_SITE_LOCAL_URL:-}" ]] && echo "WPSYNC_SITE_LOCAL_URL=$WPSYNC_SITE_LOCAL_URL"
    [[ -n "${WPSYNC_SITE_LOCAL_URLS:-}" ]] && echo "WPSYNC_SITE_LOCAL_URLS=\"$WPSYNC_SITE_LOCAL_URLS\""
    [[ -n "${WPSYNC_BROKEN_PLUGINS:-}" ]] && echo "WPSYNC_BROKEN_PLUGINS=\"$WPSYNC_BROKEN_PLUGINS\""
} > "$PROFILE_FILE.tmp"
chmod 600 "$PROFILE_FILE.tmp"
mv "$PROFILE_FILE.tmp" "$PROFILE_FILE"

# --- Auth setup ------------------------------------------------------
SSH_OPTS_BASE=(-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -p "$WPSYNC_PORT")
ASKPASS=""

if [[ -n "${WPSYNC_SSH_KEY:-}" ]]; then
    [[ -r "$WPSYNC_SSH_KEY" ]] || { echo "❌ cannot read $WPSYNC_SSH_KEY" >&2; exit 1; }
    SSH_OPTS_BASE+=( -i "$WPSYNC_SSH_KEY" -o IdentitiesOnly=yes -o PasswordAuthentication=no )
    echo "[wp-sync] auth: SSH key"
else
    [[ -n "${WPSYNC_PASSWORD:-}" ]] || { echo "❌ WPSYNC_PASSWORD required" >&2; exit 1; }
    ASKPASS="$(mktemp -t wp-sync-askpass.XXXXXX.sh)"
    chmod 600 "$ASKPASS"
    printf '#!/usr/bin/env bash\nprintf "%%s" "${WPSYNC_PASSWORD:-}"\n' > "$ASKPASS"
    chmod +x "$ASKPASS"
    export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
    SSH_OPTS_BASE+=( -o BatchMode=no )
    echo "[wp-sync] auth: password (SSH_ASKPASS)"
fi

SSH_OPTS=("${SSH_OPTS_BASE[@]}")
SCP_OPTS=("${SSH_OPTS_BASE[@]}")

# --- Pre-flight tools -------------------------------------------------
for c in ssh scp tar rsync; do
    command -v "$c" >/dev/null || { echo "❌ missing tool: $c" >&2; exit 1; }
done

# --- Remote env probe (Docker + WP-CLI + PHP + webroot) --------------
echo "[wp-sync] probing remote..."
PROBE=$(ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
    "WEBROOT='$WPSYNC_WEBROOT' bash -s" <<'PROBE_EOF'
echo "ENV: PATH=$PATH SHELL=$SHELL"
echo "DOCKER: $([[ -f /.dockerenv ]] && echo yes || echo no)  CONTAINER: $([[ -f /run/.containerenv ]] && echo yes || echo no)"
grep -E '/(docker|containerd|kubepods)' /proc/1/cgroup 2>/dev/null | head -1 | sed 's/^/CGROUP: /'
WP_INFO=$(command -v wp && wp --info --allow-root 2>&1 | head -3 || echo "MISSING")
echo "WP_CLI: $WP_INFO"
PHP_V=$(command -v php >/dev/null && php -v 2>&1 | head -1 || echo MISSING)
echo "PHP: $PHP_V"
for f in wp-load.php wp-config.php wp-content; do
    [[ -e "$WEBROOT/$f" ]] && echo "WEBROOT: $f OK" || echo "WEBROOT: $f MISSING"
done
PROBE_EOF
)
echo "$PROBE" | sed 's/^/  /'

if ! echo "$PROBE" | grep -q "WEBROOT: wp-load.php OK"; then
    echo "❌ webroot $WPSYNC_WEBROOT is not a WordPress install" >&2; exit 1
fi
if ! echo "$PROBE" | grep -q "WP_CLI: /"; then
    echo "⚠️  wp-cli missing on remote. Activate/DB steps will fail."
    [[ "$NONINTERACTIVE" == "1" ]] || { read -r -p "Continue? [y/N] " yn; [[ "${yn:-N}" =~ ^[Yy]$ ]] || exit 1; }
fi

read -ra BROKEN_ARR <<< "${WPSYNC_BROKEN_PLUGINS:-}"

# ============================================================
# === PUSH MODE (local → remote) =============================
# ============================================================
if [[ "$DIRECTION" == "push" ]]; then

    # --- Pre-deploy backup on remote ----------------------------------
    TS=$(date -u +%Y%m%dT%H%M%SZ)
    BACKUP_PATH="/tmp/wp-sync-backup-${PROFILE}-${TS}.tar.gz"
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[DRY-RUN] ssh ... 'cd $WPSYNC_WEBROOT && tar -czf $BACKUP_PATH wp-content/'"
    else
        echo "[wp-sync] pre-deploy backup: $BACKUP_PATH"
        ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && tar -czf '$BACKUP_PATH' wp-content/ 2>&1" | sed 's/^/  /' || true
        # Try to dump DB too (best-effort)
        ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && wp --allow-root db export '${BACKUP_PATH%.tar.gz}.sql' 2>&1" | sed 's/^/  /' || true
        echo "[wp-sync] backup done. To restore: ssh ... 'cd $WPSYNC_WEBROOT && tar -xzf $BACKUP_PATH'"
    fi

    # --- Step 1: compose bundle ---------------------------------------
    BUNDLE=""
    if [[ -n "${WPSYNC_LOCAL_UPLOADS:-}${WPSYNC_LOCAL_THEMES:-}${WPSYNC_LOCAL_PLUGINS:-}" ]]; then
        echo "[wp-sync] step 1/6: composing bundle"
        [[ -d "${WPSYNC_LOCAL_ROOT:-.}" ]] || { echo "❌ local root not found" >&2; exit 1; }
        bundle_args=("$PROFILE")
        RUN "$SCRIPT_DIR/bundle.sh" "${bundle_args[@]}" 2>&1 | tail -5 || { echo "❌ bundle.sh failed" >&2; exit 1; }
        BUNDLE="${WPSYNC_LOCAL_ROOT:-.}/.dist/site-bundle.tar.gz"
        [[ -r "$BUNDLE" ]] || { echo "❌ bundle missing at $BUNDLE" >&2; exit 1; }
        echo "[wp-sync] bundle: $BUNDLE ($(( $(stat -c %s "$BUNDLE") / 1024 / 1024 )) MB)"
    fi

    # --- Step 2: ship bundle ------------------------------------------
    if [[ -n "$BUNDLE" ]]; then
        echo "[wp-sync] step 2/6: scp → $WPSYNC_USER@$WPSYNC_HOST:/tmp/site-bundle.tar.gz"
        RUN scp "${SCP_OPTS[@]}" "$BUNDLE" "$WPSYNC_USER@$WPSYNC_HOST:/tmp/site-bundle.tar.gz"
    fi

    # --- Step 3: extract -----------------------------------------------
    if [[ -n "$BUNDLE" ]]; then
        echo "[wp-sync] step 3/6: extract"
        RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && tar -xzf /tmp/site-bundle.tar.gz --no-same-owner && \
             echo '  themes:'\" && ls wp-content/themes | tr '\n' ' '\")"
    fi

    # --- Step 3b: quarantine broken plugins ---------------------------
    if (( ${#BROKEN_ARR[@]} > 0 )); then
        echo "[wp-sync] step 3b: quarantine ${BROKEN_ARR[*]}"
        for p in "${BROKEN_ARR[@]}"; do
            [[ -z "$p" ]] && continue
            RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
                "cd '$WPSYNC_WEBROOT' && rm -rf wp-content/plugins/_disabled-\$p wp-content/plugins/\$p"
        done
    fi

    # --- Step 4: WP-CLI activate --------------------------------------
    echo "[wp-sync] step 4/6: wp-cli activate"
    if [[ -n "${WPSYNC_THEMES:-}" ]]; then
        read -ra THEMES <<< "$WPSYNC_THEMES"
        ACTIVATED=0
        for t in "${THEMES[@]}"; do
            [[ -z "$t" ]] && continue
            echo "  theme: $t"
            if (( ACTIVATED == 0 )); then
                RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
                    "cd '$WPSYNC_WEBROOT' && wp --allow-root theme activate '$t' 2>&1"
                ACTIVATED=1
            else
                echo "    (parent — loaded automatically)"
            fi
        done
    fi
    if ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" "test -d $WPSYNC_WEBROOT/wp-content/plugins" 2>/dev/null; then
        readarray -t PLUGINS < <(ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && ls wp-content/plugins/ | grep -vE '^(index\.php|hostinger|litespeed|object-cache|hello)'")
        for p in "${PLUGINS[@]}"; do
            [[ -z "$p" ]] && continue
            skip=0
            for s in "${BROKEN_ARR[@]}"; do
                [[ "$p" == "$s" ]] && { skip=1; echo "  plugin: $p SKIP (broken)"; break; }
            done
            (( skip == 1 )) && continue
            echo "  plugin: $p"
            RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
                "cd '$WPSYNC_WEBROOT' && wp --allow-root plugin activate '$p' 2>&1"
        done
    fi

    # --- Step 5: DB import --------------------------------------------
    DUMP_PATH="${WPSYNC_LOCAL_DB_DUMP:-}"
    if [[ -n "$DUMP_PATH" && -r "${WPSYNC_LOCAL_ROOT:-.}/$DUMP_PATH" ]]; then
        DUMP_LOCAL="$(cd "${WPSYNC_LOCAL_ROOT:-.}" && pwd)/$DUMP_PATH"
        echo "[wp-sync] step 5/6: DB import from $DUMP_PATH"
        RUN scp "${SCP_OPTS[@]}" "$DUMP_LOCAL" "$WPSYNC_USER@$WPSYNC_HOST:/tmp/wpsync-db.sql"

        SOURCE_PREFIX=$(grep -oP "CREATE TABLE \`\K[a-zA-Z0-9]+" "$DUMP_LOCAL" | head -1)
        REMOTE_PREFIX=$(ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && wp --allow-root eval 'global \$table_prefix; echo \$table_prefix;' 2>/dev/null | tail -1")
        echo "  source prefix: ${SOURCE_PREFIX:-<none>} → remote: ${REMOTE_PREFIX:-<none>}"

        if [[ -n "$SOURCE_PREFIX" && -n "$REMOTE_PREFIX" && "$SOURCE_PREFIX" != "$REMOTE_PREFIX" ]]; then
            RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
                "cd '$WPSYNC_WEBROOT' && sed -i 's/\`${SOURCE_PREFIX}_/\`${REMOTE_PREFIX}/g' /tmp/wpsync-db.sql"
        fi

        RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && wp --allow-root db import /tmp/wpsync-db.sql"

        # URL search-replace
        SRC_URLS="${WPSYNC_SITE_LOCAL_URLS:-${WPSYNC_SITE_LOCAL_URL:-}}"
        for SRC_URL in $SRC_URLS; do
            [[ -z "$SRC_URL" || -z "${WPSYNC_SITE_REMOTE_URL:-}" ]] && continue
            RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
                "cd '$WPSYNC_WEBROOT' && wp --allow-root search-replace '$SRC_URL' '$WPSYNC_SITE_REMOTE_URL' --all-tables --skip-columns=guid"
        done

        # Step 5b: post-import fixes
        MISMATCH=0
        [[ -n "$SOURCE_PREFIX" && -n "$REMOTE_PREFIX" && "${SOURCE_PREFIX}_" != "$REMOTE_PREFIX" ]] && MISMATCH=1

        echo "[wp-sync] step 5b: post-import fixes"
        RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "SRC='$SOURCE_PREFIX' DST='$REMOTE_PREFIX' WEBROOT='$WPSYNC_WEBROOT' BROKEN='${WPSYNC_BROKEN_PLUGINS:-}' MISMATCH=$MISMATCH bash -s" <<'REMOTE_EOF'
set -uo pipefail; cd "$WEBROOT"
wp() { command wp --allow-root "$@"; }
if (( MISMATCH )); then
  wp db query "UPDATE ${DST}usermeta SET meta_key = REPLACE(meta_key, '${SRC}_', '${DST}') WHERE meta_key LIKE '${SRC}_%';"
  wp db query "UPDATE ${DST}options  SET option_name = REPLACE(option_name, '${SRC}_', '${DST}') WHERE option_name LIKE '${SRC}_%';"
  echo "  meta/option prefix rewritten ${SRC}_ -> ${DST}"
fi
wp eval '$opt=$GLOBALS["table_prefix"]."user_roles"; if(!get_option($opt)){require_once ABSPATH."wp-admin/includes/schema.php"; populate_roles(); echo "  wp_user_roles restored\n";} else echo "  wp_user_roles present\n";'
wp eval '$bad=array_filter(explode(" ","'"$BROKEN"'")); $bp=array_map(function($b){return $b."/";},$bad); $a=(array)get_option("active_plugins",[]); $n=array_values(array_filter($a,function($p)use($bp){foreach($bp as $b)if(strpos($p,$b)===0)return false;return true;})); if($n!==$a){update_option("active_plugins",$n);echo "  active_plugins scrubbed\n";}'
for t in ${DST}hostinger_reach_carts ${DST}hostinger_reach_contact_lists ${DST}hostinger_reach_forms ${DST}litespeed_url ${DST}litespeed_url_file; do
  wp db query "DROP TABLE IF EXISTS \`$t\`;" 2>/dev/null && echo "  drop $t"
done
wp eval '$u=get_users(["role"=>"administrator","number"=>1]); if($u&&!empty($u[0]->roles))echo "  roles OK: ".$u[0]->user_login." [".implode(",",$u[0]->roles)."]\n"; else {fwrite(STDERR,"  ADMIN ROLES EMPTY\n"); exit(1);}'
REMOTE_EOF

        RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && wp --allow-root elementor flush_css --regenerate && wp --allow-root cache flush && rm -f /tmp/wpsync-db.sql"
    else
        echo "[wp-sync] step 5/6: DB import skipped (no dump)"
    fi

    # --- Step 6: scrub + verify ---------------------------------------
    echo "[wp-sync] step 6/6: scrub"
    RUN ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" "rm -f /tmp/site-bundle.tar.gz"

    if [[ -n "${WPSYNC_SITE_REMOTE_URL:-}" ]] && [[ "$DRY_RUN" != "1" ]]; then
        echo "[wp-sync] verify: curl $WPSYNC_SITE_REMOTE_URL"
        CODE=$(curl -sS -o /tmp/wp-sync-verify.html -w "%{http_code}" -A "Mozilla/5.0" "${WPSYNC_SITE_REMOTE_URL}/" 2>&1 || echo "ERR")
        echo "  HTTP: $CODE  size: $(stat -c %s /tmp/wp-sync-verify.html 2>/dev/null || echo 0) bytes"
        [[ "$CODE" == "200" ]] && grep -oP '<title>[^<]+</title>' /tmp/wp-sync-verify.html | head -1 | sed 's/^/  title: /'
    fi
fi

# ============================================================
# === PULL MODE (remote → local) =============================
# ============================================================
if [[ "$DIRECTION" == "pull" ]]; then
    echo "[wp-sync] pull: $WPSYNC_USER@$WPSYNC_HOST:$WPSYNC_WEBROOT → ${WPSYNC_LOCAL_ROOT:-.}"
    mkdir -p "${WPSYNC_LOCAL_UPLOADS:-./wp-content/uploads}" \
             "${WPSYNC_LOCAL_THEMES:-./wp-content/themes}" \
             "${WPSYNC_LOCAL_PLUGINS:-./wp-content/plugins}"

    # --- Pre-pull local backup (--delete is destructive on local target) ---
    TS=$(date -u +%Y%m%dT%H%M%SZ)
    LOCAL_BACKUP="${WPSYNC_LOCAL_ROOT:-.}/.dist/wp-sync-pre-pull-${PROFILE}-${TS}.tar.gz"
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[DRY-RUN] tar -czf $LOCAL_BACKUP ${WPSYNC_LOCAL_UPLOADS:-./wp-content/uploads} ${WPSYNC_LOCAL_THEMES:-./wp-content/themes} ${WPSYNC_LOCAL_PLUGINS:-./wp-content/plugins}"
    else
        echo "[wp-sync] pre-pull local backup: $LOCAL_BACKUP"
        tar -czf "$LOCAL_BACKUP" \
            "${WPSYNC_LOCAL_UPLOADS:-./wp-content/uploads}" \
            "${WPSYNC_LOCAL_THEMES:-./wp-content/themes}" \
            "${WPSYNC_LOCAL_PLUGINS:-./wp-content/plugins}" 2>/dev/null || echo "  (no existing local dirs to backup — first pull)"
        echo "[wp-sync] backup done. To restore: tar -xzf $LOCAL_BACKUP"
    fi

    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[DRY-RUN] rsync -avz --delete -e 'ssh ...' $WPSYNC_USER@$WPSYNC_HOST:$WPSYNC_WEBROOT/wp-content/uploads/ ${WPSYNC_LOCAL_UPLOADS:-./wp-content/uploads}/"
    else
        RUN rsync -avz --delete -e "ssh ${SSH_OPTS[*]}" \
            "$WPSYNC_USER@$WPSYNC_HOST:$WPSYNC_WEBROOT/wp-content/uploads/" \
            "${WPSYNC_LOCAL_UPLOADS:-./wp-content/uploads}/"
        RUN rsync -avz --delete -e "ssh ${SSH_OPTS[*]}" \
            "$WPSYNC_USER@$WPSYNC_HOST:$WPSYNC_WEBROOT/wp-content/themes/" \
            "${WPSYNC_LOCAL_THEMES:-./wp-content/themes}/"
        RUN rsync -avz --delete -e "ssh ${SSH_OPTS[*]}" \
            "$WPSYNC_USER@$WPSYNC_HOST:$WPSYNC_WEBROOT/wp-content/plugins/" \
            "${WPSYNC_LOCAL_PLUGINS:-./wp-content/plugins}/"
    fi

    # DB dump pull (no destructive local op needed)
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[DRY-RUN] scp ... $WPSYNC_USER@$WPSYNC_HOST:db-pull.sql ${WPSYNC_LOCAL_ROOT:-.}/db-pull-${PROFILE}.sql"
    else
        ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" \
            "cd '$WPSYNC_WEBROOT' && wp --allow-root db export /tmp/db-pull-${PROFILE}.sql" | sed 's/^/  /'
        scp "${SCP_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST:/tmp/db-pull-${PROFILE}.sql" \
            "${WPSYNC_LOCAL_ROOT:-.}/db-pull-${PROFILE}.sql"
        ssh "${SSH_OPTS[@]}" "$WPSYNC_USER@$WPSYNC_HOST" "rm -f /tmp/db-pull-${PROFILE}.sql"
        echo "[wp-sync] DB dump: ${WPSYNC_LOCAL_ROOT:-.}/db-pull-${PROFILE}.sql"
    fi
fi

echo "[wp-sync] done"