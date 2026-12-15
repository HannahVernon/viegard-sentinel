#!/usr/bin/env bash
#
# viegard-deploy.sh - stand up, upgrade, and check a Viegard deployment.
#
# Commands:
#   install    First-time setup on a fresh Debian host: prerequisites, clone,
#              secrets, optional TLS certificate + renewal hook, build, start.
#   configure  Write deploy/docker-compose.generated.yml from the options
#              below and wire it in via COMPOSE_FILE in deploy/.env.  The
#              generated file is applied FIRST and your docker-compose.yml
#              is applied AFTER it, so any setting you declare in your own
#              file wins.  Re-running configure regenerates the whole file:
#              pass the complete set of options you want each time.
#   upgrade    Fast-forward to the configured branch tip (or to --pin) and
#              rebuild/restart when the deployed commit marker differs from
#              the clone HEAD (use --force to rebuild regardless).  Use
#              --require-signed so nothing is built unless the target is
#              signed by a key in the allowed-signers file (D-0090).
#   pin-images Resolve postgres and .NET base image tags to immutable digests
#              with docker (needs registry access; run by the operator, never
#              automatically) and record them in a managed block of deploy/.env
#              that docker-compose.yml reads (D-0092).  Review before upgrade.
#   install-agent
#              Install the privileged host-side agent that polls fixed-verb
#              upgrade requests from PostgreSQL through the db container.
#   status     Show container state, admin liveness, cert expiry, last backup.
#
# Common options:
#   --dir <path>      Deployment root            (default /opt/viegard-sentinel)
#   --branch <name>   Git branch to track        (default dev; main is the
#                     future release branch and currently lags dev)
#   --yes             Skip confirmation prompts
#
# Update trust options (install and upgrade; D-0090):
#   --require-signed  Verify the target commit (or annotated tag) with
#                     git verify-commit / verify-tag against an SSH
#                     allowed-signers file BEFORE any build.  Fails closed:
#                     a missing file, a missing tool, or a bad or unknown
#                     signature aborts without changing the working tree.
#   --allowed-signers <file>
#                     Allowed-signers file (default /etc/viegard/allowed_signers;
#                     must be root-owned and not group- or world-writable).
#   --pin <sha-or-tag>
#                     Deploy exactly this commit or tag instead of the branch
#                     tip.  The clone is left on a detached HEAD.
#   Without --require-signed the update is UNVERIFIED and the script says so.
#   Defaults may also be set in /etc/viegard/update.conf (KEY=value lines:
#   REQUIRE_SIGNED=1, ALLOWED_SIGNERS=<file>, PIN=<ref>); flags override it.
#   The host agent runs this script, so that file is how the agent is
#   made to verify signatures.
#
# install options:
#   --repo-url <url>  Clone source (default the public Forgejo repository)
#   --email <addr>    ACME registration email (required with --domain)
#
# install + configure options:
#   --domain <host>   Admin host name for direct TLS.  install: issues a
#                     Let's Encrypt certificate via host certbot and adds a
#                     renewal hook that copies each renewed certificate
#                     into the stack and restarts the admin service
#                     (decision record D-0034 in DECISIONS.md).  Both
#                     commands: writes the direct-TLS settings (exposure,
#                     certificate mounts, WebAuthn relying party/origin)
#                     into the generated compose file.  Omit for
#                     loopback-only exposure (default).  NOTE: port lists
#                     are appended across compose files; if your own
#                     docker-compose.yml already publishes an admin HTTPS
#                     port, keep TLS there and do not pass --domain to
#                     configure, or the two published ports will conflict.
#   --https-port <n>  Host port published for admin HTTPS (default 443)
#   --allowed-sources <cidr[,cidr...]>
#                     Admin allowlist entries (fail-closed; empty keeps
#                     loopback-only)
#   --enable-retention
#                     Adds the singleton 'maintenance' role and the
#                     reference retention periods (raw 30d, events 90d,
#                     decision chain 180d, audit 365d, dead-letters 30d,
#                     expired sessions 30d).  Override any single value by
#                     declaring it in your own docker-compose.yml.
#   --enable-syslog --syslog-sources <cidr[,cidr...]>
#                     Enables the UDP syslog listener, publishes 5514/udp,
#                     and sets its fail-closed source allowlist.  Also
#                     firewall 5514/udp at the host level and keep syslog
#                     senders on a dedicated VLAN (docs/deployment.md).
#   --protected-cidrs <cidr[,cidr...]>
#                     Your own public IPs/ranges (office, VPN, ISP, SWAG
#                     host), appended to the built-in Policy ProtectedCidrs
#                     so automation never bans them.  When syslog is enabled
#                     and this is omitted, an interactive run prompts for
#                     them; with --yes it only prints a warning.
#   --db-tls          Turns on PostgreSQL server TLS (ssl=on) for the viegard-db
#                     service, needed by Windows satellites (SslMode
#                     VerifyFull, D-0062).  Uses the admin certificate
#                     (deploy/certs/admin.crt and admin.key), so the certificate
#                     must name the host the satellites connect to.  Copies the
#                     PEMs to deploy/certs/pg owned by the postgres user,
#                     writes the ssl settings into the generated compose file,
#                     and adds a certbot hook that re-copies the certificate and
#                     restarts viegard-db after each renewal.  upgrade re-syncs
#                     the copy and restarts viegard-db when it changed.  Does not
#                     publish 5432, change the firewall, or edit pg_hba.conf
#                     (docs/deployment.md, D-0096).
#
# install-agent options:
#   --agent-deploy-dir <path>
#                     Deploy directory containing docker-compose.yml
#                     (default <deployment root>/deploy)
#   --agent-target <name>
#                     Host upgrade target name (default vm)
#   --agent-schema <name>
#                     PostgreSQL schema for Viegard objects (default viegard)
#   --agent-poll-seconds <n>
#                     Host agent polling interval in seconds (default 30)
#
# Secrets are generated only when missing and are never overwritten or
# printed.  docker-compose.yml is copied from the example only when missing;
# operator edits are never touched.  Re-running install is safe.
#
set -euo pipefail

DEFAULT_REPO_URL="https://code.hannahvernon.com/hannah-vernon/viegard-sentinel.git"
APP_UID=1654   # non-root 'app' user in the .NET base images (see TODO: per-service UIDs)
ROUTER_CREDENTIALS_KEY_SECRET="viegard-router-credentials-key"

DIR=/opt/viegard-sentinel
BRANCH=dev
REPO_URL="$DEFAULT_REPO_URL"
DOMAIN=""
EMAIL=""
HTTPS_PORT=443
ALLOWED_SOURCES=""
ENABLE_RETENTION=0
ENABLE_SYSLOG=0
SYSLOG_SOURCES=""
PROTECTED_CIDRS=""
DB_TLS=0
DB_CERT_CHANGED=0
POSTGRES_UID=999   # 'postgres' user in the postgres:17 image; must own the TLS key
ASSUME_YES=0
FORCE=0
AGENT_DEPLOY_DIR=""
AGENT_TARGET=vm
AGENT_SCHEMA=viegard
AGENT_POLL_SECONDS=30
UPDATE_CONF=/etc/viegard/update.conf
REQUIRE_SIGNED=0
ALLOWED_SIGNERS=/etc/viegard/allowed_signers
PIN=""
COMMAND="${1:-}"
[ $# -gt 0 ] && shift
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit "${1:-1}"; }
log()   { printf '\033[1;36m[viegard]\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33m[viegard]\033[0m %s\n' "$*" >&2; }
die()   { printf '\033[1;31m[viegard]\033[0m %s\n' "$*" >&2; exit 1; }

deployed_commit_file() { printf '%s/.deployed-commit' "$DIR"; }

short_commit() {
    local commit="$1"
    if [ -z "$commit" ]; then
        printf 'unknown'
    else
        printf '%.9s' "$commit"
    fi
}

read_deployed_commit() {
    local marker
    marker="$(deployed_commit_file)"
    if [ ! -f "$marker" ]; then
        return 0
    fi

    tr -d '[:space:]' < "$marker"
}

write_deployed_commit_marker() {
    local marker head
    marker="$(deployed_commit_file)"
    head="$(git -C "$DIR" rev-parse HEAD)"
    printf '%s\n' "$head" > "$marker"
    log "Recorded deployed commit $(short_commit "$head") in $marker."
}

deployed_commit_label() {
    local commit="$1"
    if [ -z "$commit" ]; then
        printf 'unknown - predates commit tracking'
    else
        short_commit "$commit"
    fi
}

# The pipeline image bakes in no roles (least privilege; .NET configuration
# arrays merge by index, so baked-in defaults leaked roles into instances
# that tried to override them - see D-0011).  The deployed compose files
# must therefore declare the pipeline roles explicitly.  Refuse to build a
# stack whose compose files never mention Viegard__Host__Roles__ so an
# upgrade cannot silently produce a role-less (or maintenance-only) pipeline.
require_declared_roles() {
    local d; d="$(compose_dir)"
    if grep -q 'Viegard__Host__Roles__' "$d/docker-compose.yml" 2>/dev/null; then
        return 0
    fi

    die "docker-compose.yml does not declare pipeline roles.  Add these lines to the viegard-pipeline service environment (the generated overlay adds maintenance at index 9):
      Viegard__Host__Roles__0: sources
      Viegard__Host__Roles__1: correlation
      Viegard__Host__Roles__2: classification
      Viegard__Host__Roles__3: policy
      Viegard__Host__Roles__4: actions
then run upgrade again."
}

# The Docker build context excludes .git, so SourceLink cannot stamp the
# commit SHA inside container builds.  Write the clone HEAD to a file in the
# build context; the Dockerfiles pass it to dotnet publish as
# SourceRevisionId when present.
write_build_commit_file() {
    local head
    head="$(git -C "$DIR" rev-parse HEAD)"
    printf '%s\n' "$head" > "$DIR/.build-commit"
    log "Recorded build commit $(short_commit "$head") for the container image build."
}

# ------------------------------------------------------ update trust (D-0090)

# A trust anchor (policy file, allowed-signers file) that a non-root user can
# edit defeats the check, so refuse files not owned by root or writable by
# group or others.
require_trusted_file() {
    local file="$1" owner mode
    owner="$(stat -c '%u' "$file")"
    mode="$(stat -c '%a' "$file")"
    [ "$owner" = "0" ] || die "$file must be owned by root (found uid $owner)."
    [ $(( ${mode: -2:1} & 2 )) -eq 0 ] && [ $(( ${mode: -1} & 2 )) -eq 0 ] \
        || die "$file must not be writable by group or others (mode $mode)."
}

load_update_conf() {
    [ -f "$UPDATE_CONF" ] || return 0
    require_trusted_file "$UPDATE_CONF"
    local line key value
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in ''|'#'*) continue ;; esac
        key="${line%%=*}"
        value="${line#*=}"
        [ "$key" != "$line" ] || die "Invalid line in $UPDATE_CONF: $line"
        case "$key" in
            REQUIRE_SIGNED)
                case "$value" in
                    1|yes|true)  REQUIRE_SIGNED=1 ;;
                    0|no|false)  REQUIRE_SIGNED=0 ;;
                    *) die "REQUIRE_SIGNED in $UPDATE_CONF must be 1 or 0." ;;
                esac ;;
            ALLOWED_SIGNERS) ALLOWED_SIGNERS="$value" ;;
            PIN)             PIN="$value" ;;
            *)               warn "Ignoring unknown key '$key' in $UPDATE_CONF." ;;
        esac
    done < "$UPDATE_CONF"
}

validate_pin() {
    [ -n "$PIN" ] || return 0
    case "$PIN" in
        -*|*[!A-Za-z0-9._/+-]*) die "--pin must be a commit SHA or tag name (letters, digits, . _ / + - only; no leading dash)." ;;
    esac
}

resolve_update_target() {
    TARGET_TAG=""
    if [ -n "$PIN" ]; then
        if git -C "$DIR" rev-parse --verify --quiet "refs/tags/$PIN" >/dev/null; then
            TARGET_TAG="$PIN"
            TARGET_COMMIT="$(git -C "$DIR" rev-parse --verify --quiet "refs/tags/$PIN^{commit}")" \
                || die "Tag '$PIN' does not point at a commit."
        else
            TARGET_COMMIT="$(git -C "$DIR" rev-parse --verify --quiet "$PIN^{commit}")" \
                || die "--pin '$PIN' is not a known commit or tag in the clone (is it fetched from origin?)."
        fi
    else
        TARGET_COMMIT="$(git -C "$DIR" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH^{commit}")" \
            || die "origin/$BRANCH was not found after fetch."
    fi
}

verify_update_target() {
    if [ "$REQUIRE_SIGNED" -ne 1 ]; then
        warn "UNVERIFIED UPDATE: signature verification was not requested, so this build trusts whatever the remote served.  Use --require-signed (see docs/deployment.md, Signed updates)."
        return 0
    fi

    command -v ssh-keygen >/dev/null 2>&1 \
        || die "--require-signed needs ssh-keygen (package openssh-client) and git 2.34 or later; refusing to build."
    [ -f "$ALLOWED_SIGNERS" ] \
        || die "--require-signed needs the allowed-signers file $ALLOWED_SIGNERS; refusing to build."
    require_trusted_file "$ALLOWED_SIGNERS"

    local verb="verify-commit" object="$TARGET_COMMIT"
    if [ -n "$TARGET_TAG" ] && [ "$(git -C "$DIR" cat-file -t "refs/tags/$TARGET_TAG")" = "tag" ]; then
        verb="verify-tag"
        object="refs/tags/$TARGET_TAG"
    fi

    # -c on the command line outranks any gpg.* value in the clone's own config.
    if git -C "$DIR" -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen \
            -c "gpg.ssh.allowedSignersFile=$ALLOWED_SIGNERS" "$verb" "$object"; then
        log "Signature verified ($verb) for $(short_commit "$TARGET_COMMIT")."
    else
        die "Signature verification FAILED for $(short_commit "$TARGET_COMMIT") ($verb); refusing to build.  The working tree was not changed."
    fi
}

# Move the clone to the verified target.  Nothing is checked out until
# verification has passed, so an unsigned or tampered commit is never present
# in the working tree at build time.
advance_to_verified_target() {
    validate_pin
    resolve_update_target
    verify_update_target
    if [ -n "$PIN" ]; then
        log "Pinned to $(short_commit "$TARGET_COMMIT")${TARGET_TAG:+ (tag $TARGET_TAG)}; the clone will be on a detached HEAD."
        git -C "$DIR" switch --detach "$TARGET_COMMIT"
    else
        git -C "$DIR" merge --ff-only "$TARGET_COMMIT"
    fi
    if [ "$REQUIRE_SIGNED" -eq 1 ] && [ "$(git -C "$DIR" rev-parse HEAD)" != "$TARGET_COMMIT" ]; then
        die "HEAD is not at the verified commit $(short_commit "$TARGET_COMMIT") (local commits ahead of origin/$BRANCH?); refusing to build."
    fi
}

load_update_conf

while [ $# -gt 0 ]; do
    case "$1" in
        --dir)              DIR="$2"; shift 2 ;;
        --branch)           BRANCH="$2"; shift 2 ;;
        --repo-url)         REPO_URL="$2"; shift 2 ;;
        --domain)           DOMAIN="$2"; shift 2 ;;
        --email)            EMAIL="$2"; shift 2 ;;
        --https-port)       HTTPS_PORT="$2"; shift 2 ;;
        --allowed-sources)  ALLOWED_SOURCES="$2"; shift 2 ;;
        --enable-retention) ENABLE_RETENTION=1; shift ;;
        --enable-syslog)    ENABLE_SYSLOG=1; shift ;;
        --syslog-sources)   SYSLOG_SOURCES="$2"; shift 2 ;;
        --protected-cidrs)  PROTECTED_CIDRS="$2"; shift 2 ;;
        --db-tls)           DB_TLS=1; shift ;;
        --agent-deploy-dir) AGENT_DEPLOY_DIR="$2"; shift 2 ;;
        --agent-target)     AGENT_TARGET="$2"; shift 2 ;;
        --agent-schema)     AGENT_SCHEMA="$2"; shift 2 ;;
        --agent-poll-seconds) AGENT_POLL_SECONDS="$2"; shift 2 ;;
        --yes)              ASSUME_YES=1; shift ;;
        --force)            FORCE=1; shift ;;
        --require-signed)   REQUIRE_SIGNED=1; shift ;;
        --allowed-signers)  ALLOWED_SIGNERS="$2"; shift 2 ;;
        --pin)              PIN="$2"; shift 2 ;;
        -h|--help)          usage 0 ;;
        *)                  die "Unknown option: $1 (try --help)" ;;
    esac
done

case "$BRANCH" in
    dev|main) ;;
    *) warn "Branch '$BRANCH' is not dev or main; proceeding, but only dev and main are supported branches." ;;
esac

confirm() {
    [ "$ASSUME_YES" -eq 1 ] && return 0
    printf '%s [y/N] ' "$1"
    read -r reply
    case "$reply" in y|Y|yes|YES) return 0 ;; *) die "Aborted." ;; esac
}

require_root() {
    [ "$(id -u)" -eq 0 ] || die "This command must run as root (docker, chown $APP_UID, certbot)."
}

compose_dir() { printf '%s/deploy' "$DIR"; }

# ---------------------------------------------------------------- install --

install_prerequisites() {
    log "Installing prerequisites (git, docker, compose plugin, openssl${DOMAIN:+, certbot})..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    # Debian package names; docker compose v2 ships as docker-compose-v2 on
    # current Debian and as docker-compose-plugin from Docker's own apt repo.
    local pkgs="git openssl docker.io"
    if apt-cache show docker-compose-v2 >/dev/null 2>&1; then
        pkgs="$pkgs docker-compose-v2"
    elif apt-cache show docker-compose-plugin >/dev/null 2>&1; then
        pkgs="$pkgs docker-compose-plugin"
    fi
    [ -n "$DOMAIN" ] && pkgs="$pkgs certbot"
    # shellcheck disable=SC2086
    apt-get install -y -qq $pkgs
    systemctl enable --now docker >/dev/null 2>&1 || true
    docker compose version >/dev/null 2>&1 \
        || die "docker compose v2 is not available after install; install the compose plugin manually and re-run."
}

clone_or_update_repo() {
    if [ -d "$DIR/.git" ]; then
        log "Repository already present at $DIR; fetching and switching to '$BRANCH'."
        git -C "$DIR" fetch origin --tags
        git -C "$DIR" switch "$BRANCH"
        advance_to_verified_target
    else
        log "Cloning $REPO_URL (branch $BRANCH) into $DIR..."
        git clone --branch "$BRANCH" "$REPO_URL" "$DIR"
        advance_to_verified_target
    fi
}

create_secret() {
    # create_secret <file> <byte-count>  - generate only when missing; never print.
    local file="$1" bytes="$2"
    if [ -f "$file" ]; then
        log "Secret $(basename "$file") already exists; keeping it."
    else
        (umask 077 && openssl rand -base64 "$bytes" | tr -d '\n' > "$file")
        log "Generated secret $(basename "$file")."
    fi
    chown "$APP_UID" "$file"
    chmod 400 "$file"
}

ensure_router_credentials_key_secret() {
    local d; d="$(compose_dir)"
    mkdir -p "$d/secrets"
    create_secret "$d/secrets/$ROUTER_CREDENTIALS_KEY_SECRET" 32
    chmod 755 "$d/secrets"                          # container user must traverse
}

prepare_secrets_and_dirs() {
    local d; d="$(compose_dir)"
    log "Preparing directories and secrets under $d..."
    mkdir -p "$d/secrets" "$d/data/postgres" "$d/backups/postgres" "$d/data/dataprotection-keys"
    chmod 700 "$d/backups/postgres"                 # dumps hold mail bodies + security history
    chown "$APP_UID" "$d/data/dataprotection-keys"
    chmod 700 "$d/data/dataprotection-keys"
    create_secret "$d/secrets/viegard-db-password" 24
    create_secret "$d/secrets/viegard-admin-bootstrap-password" 32
    ensure_router_credentials_key_secret
    chmod 755 "$d/secrets"                          # container user must traverse
}

prepare_compose_file() {
    local d; d="$(compose_dir)"
    if [ -f "$d/docker-compose.yml" ]; then
        log "docker-compose.yml already exists; not touching it."
    else
        cp "$d/docker-compose.example.yml" "$d/docker-compose.yml"
        log "Created docker-compose.yml from the example (stays out of git)."
    fi
}

issue_certificate() {
    [ -n "$DOMAIN" ] || return 0
    [ -n "$EMAIL" ] || die "--domain requires --email for ACME registration."
    local d hook; d="$(compose_dir)"
    hook=/etc/letsencrypt/renewal-hooks/deploy/viegard.sh

    mkdir -p "$d/certs" && chmod 755 "$d/certs"

    if [ ! -f "$hook" ]; then
        log "Writing certbot deploy hook $hook..."
        cat > "$hook" <<HOOK
#!/bin/sh
set -e
D=/etc/letsencrypt/live/$DOMAIN
T=$d/certs
cp -L "\$D/fullchain.pem" "\$T/admin.crt"
cp -L "\$D/privkey.pem"  "\$T/admin.key"
chown $APP_UID:$APP_UID "\$T/admin.crt" "\$T/admin.key"
chmod 400 "\$T/admin.crt" "\$T/admin.key"
cd $d && docker compose restart viegard-admin
HOOK
        chmod 755 "$hook"
    else
        log "Certbot deploy hook already exists; keeping it."
    fi

    if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
        log "Certificate for $DOMAIN already exists; skipping issuance."
    else
        confirm "Request a Let's Encrypt certificate for $DOMAIN now (port 80 must reach this host)?"
        certbot certonly --standalone --non-interactive --agree-tos \
            --email "$EMAIL" -d "$DOMAIN"
    fi

    # Place the current PEMs without waiting for the first renewal.  The
    # compose restart inside the hook is harmless before first start.
    log "Copying certificate into $d/certs..."
    sh "$hook" || true
}

start_stack() {
    local d; d="$(compose_dir)"
    write_build_commit_file
    log "Building and starting the stack (first start applies EF Core migrations)..."
    (cd "$d" && docker compose up -d --build)
}

admin_probe_urls() {
    # Build candidate liveness URLs from the actual published ports.  In
    # loopback mode 8080 is published on 127.0.0.1; in direct TLS mode 8443
    # is published (possibly bound to a specific address) and 8080 may not
    # respond, so probe both.  TLS probes use -k: the certificate names the
    # public host, not the IP being probed.
    local d mapping; d="$(compose_dir)"
    mapping="$( (cd "$d" && docker compose port viegard-admin 8080) 2>/dev/null | head -n 1)"
    [ -n "$mapping" ] && printf 'http://%s/healthz\n' "${mapping/0.0.0.0/127.0.0.1}"
    mapping="$( (cd "$d" && docker compose port viegard-admin 8443) 2>/dev/null | head -n 1)"
    [ -n "$mapping" ] && printf 'https://%s/healthz\n' "${mapping/0.0.0.0/127.0.0.1}"
}

admin_alive() {
    local url
    while IFS= read -r url; do
        [ -n "$url" ] || continue
        if curl -fsk --max-time 2 "$url" >/dev/null 2>&1; then
            return 0
        fi
    done <<EOF
$(admin_probe_urls)
EOF
    return 1
}

verify_stack() {
    local d ok=1; d="$(compose_dir)"
    log "Waiting for the admin liveness endpoint..."
    # Kestrel binds only after hosted startup work (for example the router credential re-protect) finishes, which can take minutes.
    local wait_s="${VIEGARD_LIVENESS_WAIT_S:-300}"
    for _ in $(seq 1 $((wait_s / 2))); do
        if admin_alive; then
            ok=0; break
        fi
        sleep 2
    done
    (cd "$d" && docker compose ps)
    if [ "$ok" -eq 0 ]; then
        log "Admin liveness check passed."
    else
        warn "Admin liveness check did not pass within ${wait_s}s.  Inspect: (cd $d && docker compose logs -t --tail 50)"
        return 1
    fi
}

post_install_checklist() {
    cat <<'CHECK'

------------------------------------------------------------------------
Post-install checklist (edit deploy/docker-compose.yml, then
`docker compose up -d` from the deploy directory to apply):

 1. First login: user 'admin', password = contents of
    deploy/secrets/viegard-admin-bootstrap-password (root-readable only;
    forced password change + TOTP enrollment on first login; store the
    recovery codes OUTSIDE Viegard).
 2. Direct TLS, admin allowlist, retention, and syslog can all be written
    for you by the configure command (generated file loses to any setting
    you declare in docker-compose.yml):
      viegard-deploy.sh configure --domain <host> \
        --allowed-sources <cidr,...> --enable-retention \
        --enable-syslog --syslog-sources <cidr,...>
 3. Data sources ship disabled; enable deliberately, one at a time
    (docs/swag-syslog-setup.md for SWAG; firewall UDP 5514 via the
    DOCKER-USER chain per docs/deployment.md).
 4. Retention is fail-safe OFF until configured (--enable-retention above
    writes the reference periods; example values in the Data retention
    section of docs/deployment.md).
 5. Run the backup restore drill (docs/deployment.md section 4) once the
    first dump appears in deploy/backups/postgres/.
 6. Windows satellites: PostgreSQL server TLS (ssl=on, hostssl-only
    pg_hba.conf lines for viegard_sat_ roles) and the DOCKER-USER rule that
    restricts 5432 to the satellite IPs are REQUIRED before publishing
    5432; satellites connect with SslMode VerifyFull.  See
    docs/satellite-windows.md and docs/deployment.md.
------------------------------------------------------------------------
CHECK
}

cmd_install() {
    require_root
    command -v curl >/dev/null 2>&1 || apt-get install -y -qq curl
    install_prerequisites
    clone_or_update_repo
    prepare_secrets_and_dirs
    prepare_compose_file
    issue_certificate
    if any_configure_flags; then
        [ "$ENABLE_SYSLOG" -eq 1 ] && [ -z "$SYSLOG_SOURCES" ] && die "--enable-syslog requires --syslog-sources (the allowlist is fail-closed)."
        prompt_protected_cidrs
        validate_protected_cidrs
        prepare_db_tls
        generate_compose_fragment
    fi
    start_stack
    write_deployed_commit_marker
    verify_stack || true
    post_install_checklist
    log "Install complete.  Deployment root: $DIR (branch $BRANCH)."
}

# -------------------------------------------------------------- configure --

any_configure_flags() {
    [ -n "$DOMAIN" ] || [ -n "$ALLOWED_SOURCES" ] || [ "$ENABLE_RETENTION" -eq 1 ] || [ "$ENABLE_SYSLOG" -eq 1 ] || [ -n "$PROTECTED_CIDRS" ] || [ "$DB_TLS" -eq 1 ]
}

db_tls_enabled() {
    grep -qs 'ssl=on' "$(compose_dir)/docker-compose.generated.yml"
}

# Copies the admin certificate for the postgres user.  Postgres refuses a key
# that another user can read, and it runs as a different UID than the admin.
# Sets DB_CERT_CHANGED=1 when the copy changed.
sync_db_tls_certs() {
    local d src dst; d="$(compose_dir)"; src="$d/certs"; dst="$d/certs/pg"
    [ -f "$src/admin.crt" ] && [ -f "$src/admin.key" ] \
        || die "Database TLS needs $src/admin.crt and admin.key (install --domain --email, or place the PEMs manually)."
    mkdir -p "$dst"
    chmod 755 "$dst"
    if cmp -s "$src/admin.crt" "$dst/server.crt" && cmp -s "$src/admin.key" "$dst/server.key"; then
        return 0
    fi
    install -m 644 -o "$POSTGRES_UID" -g "$POSTGRES_UID" "$src/admin.crt" "$dst/server.crt"
    install -m 600 -o "$POSTGRES_UID" -g "$POSTGRES_UID" "$src/admin.key" "$dst/server.key"
    DB_CERT_CHANGED=1
    log "Copied the certificate to $dst for PostgreSQL."
}

# Runs after the admin copy hook (certbot runs hooks in name order).
ensure_db_tls_renewal_hook() {
    local d hook; d="$(compose_dir)"
    hook=/etc/letsencrypt/renewal-hooks/deploy/zviegard-db-tls.sh
    if [ ! -d "$(dirname "$hook")" ]; then
        warn "No certbot hook directory; renewed certificates reach PostgreSQL at the next 'upgrade' or 'configure --db-tls'."
        return 0
    fi
    if [ -f "$hook" ]; then
        log "Certbot database TLS hook already exists; keeping it."
        return 0
    fi
    log "Writing certbot deploy hook $hook..."
    cat > "$hook" <<HOOK
#!/bin/sh
set -e
S=$d/certs
T=$d/certs/pg
mkdir -p "\$T"
install -m 644 -o $POSTGRES_UID -g $POSTGRES_UID "\$S/admin.crt" "\$T/server.crt"
install -m 600 -o $POSTGRES_UID -g $POSTGRES_UID "\$S/admin.key" "\$T/server.key"
cd $d && docker compose restart viegard-db
HOOK
}

prepare_db_tls() {
    [ "$DB_TLS" -eq 1 ] || return 0
    sync_db_tls_certs
    ensure_db_tls_renewal_hook
}

# Accepts a literal IPv4/IPv6 address or CIDR; rejects a /0 prefix and anything else.
valid_protected_entry() {
    local entry="$1" addr prefix octet
    addr="${entry%%/*}"
    prefix=""
    [ "$entry" != "$addr" ] && prefix="${entry#*/}"
    if [ "$entry" != "$addr" ] && [ -z "$prefix" ]; then
        return 1
    fi
    if [ -n "$prefix" ]; then
        [[ "$prefix" =~ ^[0-9]{1,3}$ ]] || return 1
        [ "$((10#$prefix))" -ge 1 ] || return 1
    fi
    if [[ "$addr" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        [ -z "$prefix" ] || [ "$((10#$prefix))" -le 32 ] || return 1
        local IFS=.
        for octet in $addr; do [ "$((10#$octet))" -le 255 ] || return 1; done
        return 0
    fi
    if [[ "$addr" == *:* && "$addr" =~ ^[0-9A-Fa-f:]+$ ]]; then
        [ -z "$prefix" ] || [ "$((10#$prefix))" -le 128 ] || return 1
        return 0
    fi
    return 1
}

validate_protected_cidrs() {
    local item cleaned=""
    local IFS=','
    for item in $PROTECTED_CIDRS; do
        item="$(printf '%s' "$item" | tr -d '[:space:]')"
        [ -n "$item" ] || continue
        valid_protected_entry "$item" || die "Protected CIDR '$item' is not a valid IP address or CIDR (a /0 prefix is refused)."
        cleaned="${cleaned:+$cleaned,}$item"
    done
    PROTECTED_CIDRS="$cleaned"
}

# First-run prompt: the built-in protected list covers private and loopback
# space only.  The operator's own public addresses must be added so a forged
# or mistaken log line can never lead to banning the operator.
prompt_protected_cidrs() {
    [ "$ENABLE_SYSLOG" -eq 1 ] || return 0
    [ -z "$PROTECTED_CIDRS" ] || return 0
    if [ "$ASSUME_YES" -eq 1 ] || [ ! -t 0 ]; then
        warn "No --protected-cidrs given: your own public IPs/ranges are NOT protected from automated bans.  Re-run configure with --protected-cidrs <cidr,...>."
        return 0
    fi
    printf 'Enter your own public IPs or CIDR ranges (office, VPN, ISP, SWAG host), comma separated,\n' >&2
    printf 'to protect them from automated bans (blank to skip): ' >&2
    read -r PROTECTED_CIDRS
    [ -n "$PROTECTED_CIDRS" ] || warn "No protected CIDRs entered; your own public addresses can be banned if they appear in logs."
}

emit_csv_env() {
    # emit_csv_env <out-file> <env-prefix> <start-index> <csv>
    # Generated array entries start at a high index so they never collide
    # with operator-declared __0..__N entries in docker-compose.yml
    # (the .NET configuration binder orders sparse indices numerically).
    local out="$1" prefix="$2" index="$3" csv="$4" item
    local IFS=','
    for item in $csv; do
        item="$(printf '%s' "$item" | tr -d '[:space:]')"
        [ -n "$item" ] || continue
        printf '      %s__%s: "%s"\n' "$prefix" "$index" "$item" >> "$out"
        index=$((index + 1))
    done
}

generate_compose_fragment() {
    local d out tmp; d="$(compose_dir)"
    out="$d/docker-compose.generated.yml"
    tmp="$out.tmp"

    {
        printf '# GENERATED by viegard-deploy.sh - do not hand-edit.\n'
        printf '# Applied BEFORE docker-compose.yml (see COMPOSE_FILE in .env), so any\n'
        printf '# setting you declare in docker-compose.yml overrides this file.\n'
        printf '# Regenerate with: viegard-deploy.sh configure <options>\n'
        printf 'services:\n'
    } > "$tmp"

    if [ -n "$DOMAIN" ] || [ -n "$ALLOWED_SOURCES" ]; then
        printf '  viegard-admin:\n' >> "$tmp"
        printf '    environment:\n' >> "$tmp"
        if [ -n "$DOMAIN" ]; then
            cat >> "$tmp" <<TLS
      Viegard__Admin__Exposure: direct
      Viegard__Admin__Tls__CertificatePath: /run/viegard/certs/admin.crt
      Viegard__Admin__Tls__KeyPath: /run/viegard/certs/admin.key
      Viegard__Admin__Tls__Port: "8443"
      Viegard__Admin__WebAuthn__RelyingPartyId: $DOMAIN
      Viegard__Admin__WebAuthn__Origins__0: https://$DOMAIN
TLS
        fi
        [ -n "$ALLOWED_SOURCES" ] && emit_csv_env "$tmp" "Viegard__Admin__AllowedSources" 50 "$ALLOWED_SOURCES"
        if [ -n "$DOMAIN" ]; then
            cat >> "$tmp" <<TLSMOUNT
    volumes:
      - ./certs:/run/viegard/certs:ro
    ports:
      - "$HTTPS_PORT:8443"
TLSMOUNT
        fi
    fi

    if [ "$ENABLE_RETENTION" -eq 1 ] || [ "$ENABLE_SYSLOG" -eq 1 ] || [ -n "$PROTECTED_CIDRS" ]; then
        printf '  viegard-pipeline:\n' >> "$tmp"
        printf '    environment:\n' >> "$tmp"
        if [ "$ENABLE_RETENTION" -eq 1 ]; then
            cat >> "$tmp" <<'RETENTION'
      # Singleton maintenance role at a high index so it never collides
      # with the Roles__0..N your docker-compose.yml declares.
      Viegard__Host__Roles__9: maintenance
      Viegard__Retention__RawObservationsDays: "30"
      Viegard__Retention__EventsDays: "90"
      Viegard__Retention__IncidentsDays: "180"
      Viegard__Retention__ClassificationsDays: "180"
      Viegard__Retention__DecisionsDays: "180"
      Viegard__Retention__ActionsDays: "180"
      Viegard__Retention__AuditRecordsDays: "365"
      Viegard__Retention__DeadLetteredQueueMessagesDays: "30"
      Viegard__Retention__ExpiredAdminSessionsDays: "30"
RETENTION
        fi
        # Entries append to the built-in Policy ProtectedCidrs (index 50+ avoids collisions).
        [ -n "$PROTECTED_CIDRS" ] && emit_csv_env "$tmp" "Viegard__Policy__ProtectedCidrs" 50 "$PROTECTED_CIDRS"
        if [ "$ENABLE_SYSLOG" -eq 1 ]; then
            printf '      Viegard__Sources__Syslog__Enabled: "true"\n' >> "$tmp"
            [ -n "$SYSLOG_SOURCES" ] && emit_csv_env "$tmp" "Viegard__Sources__Syslog__AllowedSources" 50 "$SYSLOG_SOURCES"
            cat >> "$tmp" <<'SYSLOGPORT'
    ports:
      - "5514:5514/udp"
SYSLOGPORT
        fi
    fi

    if [ "$DB_TLS" -eq 1 ]; then
        # The postgres image runs 'postgres' by default; this command only adds
        # the ssl settings.  If your docker-compose.yml declares its own command
        # for viegard-db, that one replaces this and must carry the same flags.
        cat >> "$tmp" <<'DBTLS'
  viegard-db:
    command:
      - postgres
      - -c
      - ssl=on
      - -c
      - ssl_cert_file=/var/lib/postgresql/certs/server.crt
      - -c
      - ssl_key_file=/var/lib/postgresql/certs/server.key
    volumes:
      - ./certs/pg:/var/lib/postgresql/certs:ro
DBTLS
    fi

    mv "$tmp" "$out"
    log "Wrote $out."

    # Wire the layering into .env: generated file first, operator file last
    # (later files win per setting).
    local envfile="$d/.env" wanted="COMPOSE_FILE=docker-compose.generated.yml:docker-compose.yml"
    if [ -f "$envfile" ] && grep -q '^COMPOSE_FILE=' "$envfile"; then
        if ! grep -qxF "$wanted" "$envfile"; then
            sed -i "s|^COMPOSE_FILE=.*|$wanted|" "$envfile"
            log "Updated COMPOSE_FILE in $envfile."
        fi
    else
        printf '%s\n' "$wanted" >> "$envfile"
        log "Added COMPOSE_FILE to $envfile."
    fi

    if docker compose version >/dev/null 2>&1; then
        if (cd "$d" && docker compose config --quiet); then
            log "Merged compose configuration validated."
        else
            die "docker compose config rejected the merged configuration; inspect $out and docker-compose.yml."
        fi
    fi
}

cmd_configure() {
    require_root
    local d; d="$(compose_dir)"
    [ -f "$d/docker-compose.yml" ] || die "$d/docker-compose.yml not found; run install first."
    any_configure_flags || die "configure needs at least one option (--domain, --allowed-sources, --enable-retention, --enable-syslog, --protected-cidrs); pass the complete set you want each run."
    [ "$ENABLE_SYSLOG" -eq 1 ] && [ -z "$SYSLOG_SOURCES" ] && die "--enable-syslog requires --syslog-sources (the allowlist is fail-closed)."
    if [ -n "$DOMAIN" ] && [ ! -f "$d/certs/admin.crt" ]; then
        warn "No certificate at $d/certs/admin.crt yet; direct TLS will not start until one exists (run install --domain --email, or place PEMs manually)."
    fi
    prompt_protected_cidrs
    validate_protected_cidrs
    prepare_db_tls
    generate_compose_fragment
    log "Apply with: cd $d && docker compose up -d"
    [ "$DB_TLS" -eq 1 ] && log "Database TLS needs a viegard-db restart: docker compose up -d recreates it when its definition changed, or run docker compose restart viegard-db."
}

# ---------------------------------------------------------------- upgrade --

cmd_upgrade() {
    require_root
    [ -d "$DIR/.git" ] || die "$DIR is not a Viegard clone; run install first."
    local d current before after deployed marker_matches; d="$(compose_dir)"

    current="$(git -C "$DIR" branch --show-current)"
    if [ -z "$PIN" ] && [ "$current" != "$BRANCH" ]; then
        log "Switching from branch '$current' to '$BRANCH'..."
        git -C "$DIR" fetch origin
        git -C "$DIR" switch "$BRANCH"
    fi

    before="$(git -C "$DIR" rev-parse HEAD)"
    git -C "$DIR" fetch origin --tags
    advance_to_verified_target
    after="$(git -C "$DIR" rev-parse HEAD)"
    ensure_router_credentials_key_secret
    require_declared_roles
    if db_tls_enabled; then
        sync_db_tls_certs
        if [ "$DB_CERT_CHANGED" -eq 1 ]; then
            log "Restarting viegard-db to load the renewed certificate..."
            (cd "$d" && docker compose restart viegard-db)
        fi
    fi
    deployed="$(read_deployed_commit)"

    marker_matches=0
    [ -n "$deployed" ] && [ "$deployed" = "$after" ] && marker_matches=1

    if [ "$marker_matches" -eq 1 ] && [ "$FORCE" -eq 0 ]; then
        log "Already up to date on '$BRANCH'; clone at $(short_commit "$after"), deployed binary at $(deployed_commit_label "$deployed"); nothing to do.  Use --force to rebuild anyway."
        return 0
    fi

    if [ "$before" != "$after" ]; then
        log "Updated $(git -C "$DIR" rev-parse --short "$before")..$(git -C "$DIR" rev-parse --short "$after"):"
        git -C "$DIR" --no-pager log --oneline "$before..$after" | sed 's/^/    /'
    fi

    if [ "$FORCE" -eq 1 ]; then
        log "Force requested; clone at $(short_commit "$after"), deployed binary at $(deployed_commit_label "$deployed"); rebuilding."
    elif [ -z "$deployed" ]; then
        log "Clone at $(short_commit "$after"), deployed binary unknown - predates commit tracking; rebuilding."
    else
        log "Clone at $(short_commit "$after"), deployed binary at $(short_commit "$deployed"); rebuilding."
    fi

    confirm "Rebuild and restart the stack now (migrations apply automatically)?"
    write_build_commit_file
    (cd "$d" && docker compose up -d --build)
    verify_stack
    write_deployed_commit_marker
    log "Upgrade complete on branch '$BRANCH' at $(git -C "$DIR" rev-parse --short HEAD)."
}

# ---------------------------------------------------------- install-agent --

read_default() {
    local prompt="$1" default="$2" reply
    if [ "$ASSUME_YES" -eq 1 ]; then
        printf '%s\n' "$default"
        return
    fi

    # This function's stdout is captured by command substitution, so the
    # prompt must go to stderr or it is silently swallowed and the script
    # appears to hang while read waits on stdin.
    printf '%s [%s] ' "$prompt" "$default" >&2
    read -r reply
    if [ -n "$reply" ]; then
        printf '%s\n' "$reply"
    else
        printf '%s\n' "$default"
    fi
}

validate_agent_name() {
    local label="$1" value="$2" max="$3" length i character
    length="${#value}"
    [ "$length" -gt 0 ] || die "$label is required."
    [ "$length" -le "$max" ] || die "$label must be $max characters or fewer."
    for ((i = 0; i < length; i++)); do
        character="${value:i:1}"
        case "$character" in
            [a-z]|[0-9]|-|_) ;;
            *) die "$label must use only lowercase letters, digits, dash, and underscore." ;;
        esac
    done
}

validate_positive_integer() {
    local label="$1" value="$2" length i character
    length="${#value}"
    [ "$length" -gt 0 ] || die "$label is required."
    for ((i = 0; i < length; i++)); do
        character="${value:i:1}"
        case "$character" in
            [0-9]) ;;
            *) die "$label must be a positive integer." ;;
        esac
    done
    [ "$value" -ge 1 ] || die "$label must be at least 1."
}

validate_agent_deploy_dir() {
    local deploy_dir="$1"
    case "$deploy_dir" in
        *[[:space:]]*) die "Agent DEPLOY_DIR cannot contain whitespace because systemd reads it from an EnvironmentFile." ;;
    esac
    [ -d "$deploy_dir" ] || die "Agent DEPLOY_DIR does not exist: $deploy_dir"
    [ -f "$deploy_dir/docker-compose.yml" ] || die "docker-compose.yml not found in agent DEPLOY_DIR: $deploy_dir"
    [ -f "$deploy_dir/viegard-host-agent.sh" ] || die "viegard-host-agent.sh not found in agent DEPLOY_DIR: $deploy_dir"
}

# The unit sets ProtectHome=yes (D-0091), which hides /home, /root and
# /run/user.  A deployment root under one of those needs a drop-in that turns
# it off; otherwise the drop-in is removed so a moved deployment is re-protected.
configure_agent_home_protection() {
    local deploy_dir="$1" dropin_dir=/etc/systemd/system/viegard-host-agent.service.d
    case "$deploy_dir:$DIR" in
        /home/*|/root/*|/run/user/*|*:/home/*|*:/root/*|*:/run/user/*)
            warn "Deployment path is under /home, /root or /run/user; disabling ProtectHome for the agent via a drop-in.  Prefer a root under /opt."
            mkdir -p "$dropin_dir"
            printf '[Service]\nProtectHome=no\n' > "$dropin_dir/10-protect-home.conf"
            chmod 644 "$dropin_dir/10-protect-home.conf"
            ;;
        *)
            rm -f "$dropin_dir/10-protect-home.conf"
            rmdir "$dropin_dir" 2>/dev/null || true
            ;;
    esac
}

cmd_install_agent() {
    require_root
    local default_deploy_dir deploy_dir target schema poll_seconds conf tmp_conf unit_src unit_dest
    default_deploy_dir="${AGENT_DEPLOY_DIR:-$(compose_dir)}"
    deploy_dir="$(read_default "Host agent deploy directory" "$default_deploy_dir")"
    target="$(read_default "Host agent target name" "$AGENT_TARGET")"
    schema="$(read_default "Host agent PostgreSQL schema" "$AGENT_SCHEMA")"
    poll_seconds="$(read_default "Host agent poll interval seconds" "$AGENT_POLL_SECONDS")"

    validate_agent_name "AGENT_TARGET" "$target" 64
    validate_agent_name "AGENT_SCHEMA" "$schema" 63
    validate_positive_integer "AGENT_POLL_SECONDS" "$poll_seconds"
    validate_agent_deploy_dir "$deploy_dir"

    conf=/etc/viegard/host-agent.conf
    tmp_conf="$conf.tmp"
    unit_src="$SCRIPT_DIR/viegard-host-agent.service"
    unit_dest=/etc/systemd/system/viegard-host-agent.service
    [ -f "$unit_src" ] || die "Host agent unit not found: $unit_src"

    mkdir -p /etc/viegard
    {
        printf '# Viegard host upgrade agent configuration.\n'
        printf '# Do not store database credentials here; the agent uses psql through the viegard-db container.\n'
        printf 'DEPLOY_DIR=%s\n' "$deploy_dir"
        printf 'TARGET_NAME=%s\n' "$target"
        printf 'DB_SCHEMA=%s\n' "$schema"
        printf 'POLL_SECONDS=%s\n' "$poll_seconds"
    } > "$tmp_conf"
    chmod 600 "$tmp_conf"
    mv "$tmp_conf" "$conf"

    cp "$unit_src" "$unit_dest"
    chmod 644 "$unit_dest"
    configure_agent_home_protection "$deploy_dir"
    chmod 755 "$deploy_dir/viegard-host-agent.sh"
    systemctl daemon-reload
    systemctl enable viegard-host-agent.service >/dev/null
    systemctl restart viegard-host-agent.service

    if systemctl is-active --quiet viegard-host-agent.service; then
        log "Host agent installed and running for target '$target'."
    else
        die "Host agent service did not start; inspect: systemctl status viegard-host-agent.service --no-pager"
    fi
}

# ------------------------------------------------------------- pin-images --

PIN_BEGIN='# BEGIN viegard pin-images (managed; rerun "viegard-deploy.sh pin-images")'
PIN_END='# END viegard pin-images'

# Prints the sha256 digest of an image reference as published by its registry.
resolve_image_digest() {
    local ref="$1" digest=""
    digest="$(docker buildx imagetools inspect "$ref" 2>/dev/null | awk '/^Digest:/ {print $2; exit}')"
    if [ -z "$digest" ]; then
        docker pull --quiet "$ref" >/dev/null 2>&1 || return 1
        digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$ref" 2>/dev/null | head -n 1)"
        digest="${digest#*@}"
    fi
    case "$digest" in
        sha256:????????????????????????????????????????????????????????????????) printf '%s\n' "$digest" ;;
        *) return 1 ;;
    esac
}

cmd_pin_images() {
    require_root
    command -v docker >/dev/null 2>&1 || die "docker is required to resolve image digests."
    local d envfile tmp block name ref digest
    d="$(compose_dir)"
    [ -f "$d/docker-compose.yml" ] || die "$d/docker-compose.yml not found; run install first."
    envfile="$d/.env"
    block="$PIN_BEGIN"$'\n'
    for pair in \
        "POSTGRES_IMAGE=postgres:17" \
        "DOTNET_SDK_IMAGE=mcr.microsoft.com/dotnet/sdk:10.0" \
        "DOTNET_ASPNET_IMAGE=mcr.microsoft.com/dotnet/aspnet:10.0" \
        "DOTNET_RUNTIME_IMAGE=mcr.microsoft.com/dotnet/runtime:10.0"; do
        name="${pair%%=*}"; ref="${pair#*=}"
        digest="$(resolve_image_digest "$ref")" || die "Could not resolve a digest for $ref; nothing was written."
        log "$ref -> $digest"
        block+="$name=$ref@$digest"$'\n'
    done
    block+="$PIN_END"$'\n'

    tmp="$(mktemp "$d/.env.XXXXXX")"
    if [ -f "$envfile" ]; then
        awk -v b="$PIN_BEGIN" -v e="$PIN_END" '$0==b {skip=1} !skip {print} $0==e {skip=0}' "$envfile" > "$tmp"
        chmod --reference="$envfile" "$tmp"
    else
        chmod 600 "$tmp"
    fi
    printf '%s' "$block" >> "$tmp"
    mv "$tmp" "$envfile"
    log "Wrote pinned base images to $envfile."
    log "Review them, then apply with: cd $d && docker compose up -d --build"
    warn "A digest records what the registry served just now; it does not prove the image is trustworthy.  Compare against the publisher's notes before relying on it."
}
# ----------------------------------------------------------------- status --

cmd_status() {
    [ -d "$DIR/.git" ] || die "$DIR is not a Viegard clone."
    local d clone_commit deployed_commit; d="$(compose_dir)"
    log "Branch: $(git -C "$DIR" branch --show-current) @ $(git -C "$DIR" rev-parse --short HEAD)"
    clone_commit="$(git -C "$DIR" rev-parse HEAD)"
    deployed_commit="$(read_deployed_commit)"
    log "Clone commit: $(short_commit "$clone_commit")"
    log "Deployed commit: $(deployed_commit_label "$deployed_commit")"
    if [ -n "$deployed_commit" ] && [ "$deployed_commit" != "$clone_commit" ]; then
        warn "Clone HEAD and deployed binary differ; run upgrade to rebuild the deployed services."
    fi
    (cd "$d" && docker compose ps) || true
    if admin_alive; then
        log "Admin liveness: OK"
    else
        warn "Admin liveness: NOT RESPONDING on any published admin port"
    fi
    if [ -f "$d/certs/admin.crt" ]; then
        log "Admin certificate: $(openssl x509 -in "$d/certs/admin.crt" -noout -enddate | sed 's/notAfter=/expires /')"
    fi
    if db_tls_enabled; then
        if [ -f "$d/certs/pg/server.crt" ]; then
            log "Database TLS: enabled; certificate $(openssl x509 -in "$d/certs/pg/server.crt" -noout -enddate | sed 's/notAfter=/expires /')"
            cmp -s "$d/certs/admin.crt" "$d/certs/pg/server.crt" || warn "Database certificate differs from the admin certificate; run upgrade to re-sync and restart viegard-db."
        else
            warn "Database TLS is configured but $d/certs/pg/server.crt is missing."
        fi
    fi
    local last_dump
    last_dump="$(find "$d/backups/postgres" -maxdepth 1 -name '*.dump' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | cut -d' ' -f2- || true)"
    if [ -n "$last_dump" ]; then
        log "Latest backup: $(basename "$last_dump") ($(date -r "$last_dump" '+%Y-%m-%d %H:%M %Z'))"
    else
        warn "No database dumps found in $d/backups/postgres/."
    fi
}

# ------------------------------------------------------------------- main --

case "$COMMAND" in
    install)       cmd_install ;;
    configure)     cmd_configure ;;
    upgrade)       cmd_upgrade ;;
    pin-images)    cmd_pin_images ;;
    install-agent) cmd_install_agent ;;
    status)        cmd_status ;;
    -h|--help|help) usage 0 ;;
    *) usage 1 ;;
esac
