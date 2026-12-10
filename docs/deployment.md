# Deploying Viegard

This runbook covers deploying the Viegard stack with Docker Compose and verifying it, including the post-deployment backup restore drill.  It reflects a verified deployment (2026-08-25) on a Debian 13 Docker host.  All addresses and names below are placeholders; substitute your own.

## Prerequisites

- Docker Engine with the Compose plugin
- A clone of this repository on the host

## Scripted deployment

`deploy/viegard-deploy.sh` automates this runbook end to end on a Debian host.  The manual sections below remain the reference for what the script does and for deployments that need to deviate.

```bash
# Fresh host, loopback-only admin (default):
sudo ./viegard-deploy.sh install

# Fresh host with direct TLS (issues the certificate via host certbot and
# installs the D-0034 renewal hook):
sudo ./viegard-deploy.sh install --domain admin.example.com --email you@example.com

# Upgrade an existing deployment (pulls the tracked branch, rebuilds when
# the deployed commit marker differs from clone HEAD, verifies liveness after):
sudo ./viegard-deploy.sh upgrade

# Track main instead of dev (main is the future release branch):
sudo ./viegard-deploy.sh upgrade --branch main

# Health, clone/deployed commits, cert expiry, and latest-backup overview:
./viegard-deploy.sh status

# Write the automatable compose settings for you (direct TLS, admin
# allowlist, retention with the reference periods, syslog listener):
sudo ./viegard-deploy.sh configure --domain admin.example.com \
    --allowed-sources 192.0.2.0/24 --enable-retention \
    --enable-syslog --syslog-sources 192.0.2.10 \
    --protected-cidrs 198.51.100.7,203.0.113.0/28
```

The `configure` command writes `deploy/docker-compose.generated.yml` and points `COMPOSE_FILE` in `deploy/.env` at `docker-compose.generated.yml:docker-compose.yml`.  Compose applies the files left to right with later files winning per setting, so the generated file provides defaults and **your `docker-compose.yml` always has the final word**: re-declare any variable there to override the generated value.  Re-running `configure` regenerates the whole generated file from the options given, so pass the complete set you want each run.  Generated array entries (allowlists, the maintenance role) use high indices (`__9`, `__50`+) so they never collide with the `__0..N` entries your own file declares.  One caution: published port lists are appended across files, so if your `docker-compose.yml` already publishes an admin HTTPS port, keep TLS configuration there and do not pass `--domain` to `configure`.

**Protect your own public addresses.**  The built-in `Policy:ProtectedCidrs` list covers private, loopback, link-local, and CGNAT space only.  Your own public addresses (office, VPN egress, ISP block, the SWAG host's public address) are not in it, so a forged or mistaken log line naming one could lead to a ban.  `--protected-cidrs <cidr,...>` writes them as `Viegard__Policy__ProtectedCidrs__50` and up, which append to the built-in list.  When `--enable-syslog` is used without it, an interactive `install` or `configure` prompts for the list and a run with `--yes` or without a terminal prints a warning.  Entries are validated (a `/0` prefix is refused).  The same list also guards DoH and JetPack feed content (D-0080) and the DoH probe (D-0082).

### Pipeline roles are declared explicitly

The pipeline image bakes in no roles.  Every deployment declares the roles each instance runs, because .NET configuration arrays merge by index: a baked-in default list cannot be safely overridden by a shorter list (an instance declaring only `sources` would silently inherit the remaining defaults - this happened in production and is recorded in D-0011).  The pipeline service in `docker-compose.yml` declares:

```yaml
Viegard__Host__Roles__0: sources
Viegard__Host__Roles__1: correlation
Viegard__Host__Roles__2: classification
Viegard__Host__Roles__3: policy
Viegard__Host__Roles__4: actions
```

The generated overlay adds `maintenance` at index 9.  The correlation, policy, actions, and maintenance roles are singletons: exactly one instance in the whole deployment may carry each.  A host with no declared roles fails startup validation, and `upgrade` refuses to rebuild a stack whose compose files never mention `Viegard__Host__Roles__`, so a deployment created before this change cannot silently degrade; add the lines above to the pipeline service once and re-run the upgrade.

Safety properties: secrets are generated only when missing and never overwritten or printed; an existing `docker-compose.yml` is never touched; certificate issuance is skipped when the certificate already exists; re-running `install` is safe.  The script writes `$DIR/.deployed-commit` after a successful install or upgrade rebuild.  Upgrade compares that marker with clone HEAD after pull, so an unchanged clone is not enough to skip rebuilding if the deployed binary is older.  `status` reports both values and warns when they differ.  The script does not edit `docker-compose.yml` for you - after a fresh install it prints a checklist of the operator-specific settings (exposure mode, WebAuthn relying party, AllowedSources, retention periods, data sources).

## Remote upgrades

Remote host upgrades use a fixed-verb trust path.  The admin UI inserts a `host_upgrade_commands` row for the selected target; it never receives the Docker socket, database credentials for the Linux agent, Windows elevation rights, or host execution rights.  The `vm` target is handled by a small root-owned agent on the Docker host.  That agent already has the Docker privileges required to run an upgrade, polls the database through the adjacent `viegard-db` container, claims a Pending row for `vm`, and runs only `deploy/viegard-deploy.sh upgrade --yes` with no operator-supplied command parameters.

Install the host agent from the deployment clone:

```bash
sudo ./viegard-deploy.sh install-agent
```

The installer writes `/etc/viegard/host-agent.conf`, copies `deploy/viegard-host-agent.service` into systemd, enables the service, and starts it.  The configuration file is simple `KEY=value` text:

```text
DEPLOY_DIR=/opt/viegard-sentinel/deploy
TARGET_NAME=vm
DB_SCHEMA=viegard
POLL_SECONDS=30
```

Do not store database credentials in this file.  The agent runs `psql` through the `viegard-db` container with `docker compose exec`, so it uses the local database container context rather than a separate password.  If your deployment root is not `/opt/viegard-sentinel`, pass `--dir <root>` or `--agent-deploy-dir <root>/deploy` to `install-agent`.

Operators request a host upgrade from **Configuration** -> **Upgrades** after step-up verification.  The page lists known targets from `vm`, registered satellite upgrade agents, and command history, and it accepts a validated new target for a newly configured satellite.  It shows recent command history across all targets, status, and the captured tail of the script output with terminal color sequences removed.  The command table refreshes itself in place on the operator's configured status-refresh interval, so a running upgrade's status, start and finish times, and output detail appear without a manual page reload.  While the VM upgrade runs, the admin UI may briefly disconnect because its own container is rebuilt and restarted; the refresher tolerates this and resumes on the next tick.  If no agent is installed or running for the chosen target, the command stays Pending; the UI flags Pending requests older than a few minutes so the operator can check the service.

Requests are single-flight per target: a new request is rejected while an existing command for that target is Pending or Running.  After any finished command, the store enforces a 10-minute cooldown before accepting another request for the same target.  These checks are enforced in the command store, not only in the UI.

Windows satellites use the same fixed-verb command table with per-satellite targets.  The Windows service claims only its configured target, starts the registered scheduled task for elevation, and reports completion after restart from its local state file and deployed-commit marker.  Configure the satellite-side agent through the installer workflow documented in [satellite-windows.md](satellite-windows.md).

## 1. Prepare secrets and directories

Each secret is one file in `deploy/secrets/`; the file name is the secret name (D-0006).  These directories are gitignored and must never be committed.

```bash
cd deploy
mkdir -p secrets data/postgres backups/postgres data/dataprotection-keys
chmod 700 backups/postgres      # dumps will contain full email bodies and security history
chown 1654 data/dataprotection-keys && chmod 700 data/dataprotection-keys   # admin's ASP.NET Data Protection keys
openssl rand -base64 24 | tr -d '\n' > secrets/viegard-db-password
openssl rand -base64 32 | tr -d '\n' > secrets/viegard-router-credentials-key

# The viegard-pipeline and viegard-admin containers run as the non-root
# 'app' user (UID 1654) from the .NET base images.  Root-owned mode-600
# files are unreadable to them; the directory also needs traversal.
chown 1654 secrets/viegard-db-password
chown 1654 secrets/viegard-router-credentials-key
chmod 400 secrets/viegard-db-password
chmod 400 secrets/viegard-router-credentials-key
chmod 755 secrets
```

## 2. Configure and start

```bash
cp docker-compose.example.yml docker-compose.yml   # local copy stays out of git
docker compose up -d --build
```

First start applies EF Core migrations automatically (`Viegard:Database:AutoMigrate`).

The Dockerfiles copy restore inputs before the full source tree and use a BuildKit cache mount for `/root/.nuget/packages`, so package restores are reused across rebuilds when project files and package configuration are unchanged.  BuildKit is the default builder in current Docker Engine releases, including Docker Engine 23 and later.  The first build after enabling this layer layout still performs a full restore.

The first upgrade that includes the list-filter index migration can pause startup while PostgreSQL builds the new indexes, especially on large `audit_records` and `events` tables.  This is a one-time, bounded pause before workers start processing, and it is expected to take a minute or two on a live-sized deployment.

### Database schema

Every Viegard object lives in a dedicated PostgreSQL schema rather than `public`, controlled by `Viegard__Database__Schema` in the compose file (default `viegard`).  The pipeline creates the schema on startup if it is missing; both services must use the same value.  Names are validated fail-closed: lowercase letters, digits, and underscores only, starting with a letter, at most 63 characters.

The schema is applied via the connection `search_path`, so the migrations and queue SQL are schema-agnostic.  Keeping application objects out of `public` means a `pg_dump --schema=viegard` captures exactly the application state, and other tooling added to the same database later cannot collide with Viegard tables.

Satellite database roles created from the admin UI use the same configured schema.  Create or rotate those roles from `/configuration#satellites`; the generated password is displayed once and is not recoverable later.  Satellite roles receive explicit per-table grants only (D-0063); roles created before that change must be re-granted with **Re-apply grants** before their satellites are upgraded (see the Upgrade ordering section of [satellite-windows.md](satellite-windows.md)).

Each admin and pipeline instance reports its running build to the `instance_registry` table at startup and on a heartbeat.  The `/queues` Instances table shows the short commit SHA as Version, with the full informational version in the cell title, plus the instance start age.  Pipeline instances with a configured satellite upgrade agent also report their upgrade target, which lets **Configuration** -> **Upgrades** offer the target before any command has been sent to that satellite.  Because the Docker build context excludes `.git`, the deploy script writes the clone HEAD to a `.build-commit` file before each build and the Dockerfiles pass it to the publish as `SourceRevisionId`; a build started outside the script reports an unstamped version instead of a commit.  Registry rows not reported for 24 hours are deleted automatically by the admin service at startup and hourly, so stopped or renamed instances disappear from the Instances table after a day.

### Data retention

Retention is fail-safe by default.  Deploying the retention worker deletes nothing until explicit per-table periods exist in the database-owned `retention_settings` row; any blank period means keep that table forever.  Corrections are not purgeable because training feedback is retained.

Run retention from exactly one pipeline instance by adding the singleton `maintenance` host role.  On first maintenance startup only, the worker creates the `retention_settings` row from the configured `Viegard__Retention__*Days` values.  The deploy script's `configure --enable-retention` option writes those same seed values into the generated compose overlay.  After the row exists, the period values are owned by the admin UI at `/configuration#retention`; changing `Viegard__Retention__*Days` in the environment no longer changes effective retention.  `Viegard__Retention__BatchSize`, `StartupDelay`, and `CheckInterval` remain environment-tunable operational settings.

The worker runs shortly after startup and then once per day.  It reads the database settings fresh at the start of every cycle, so UI changes apply at the next daily retention cycle.  A purge cycle that removes one or more rows writes an audit record with per-table counts and the configured periods; a no-op cycle writes no audit record.  Every cycle, including a no-op cycle, updates the settings row with the last cycle time and per-target row counts so the admin UI can show that retention ran and deleted nothing.

### Policy thresholds

Policy review confidence, action confidence, and AI-path minimum severity are seeded once from the `Viegard__Policy__AiReviewConfidence`, `Viegard__Policy__AiActionConfidence`, and `Viegard__Policy__AiActionMinSeverity` environment values into the database-owned `policy_threshold_settings` row.  The maintenance role creates the row only if it is missing; after the row exists, operators edit the values at `/configuration#thresholds`, and changing those environment variables no longer changes effective policy thresholds.

Policy-role instances refresh threshold settings through PostgreSQL notifications with a polling fallback and keep the last-known-good values if refresh fails.  Until the settings row exists, policy evaluation uses the environment-configured values so first-start behavior is unchanged.

### MikroTik routers

The router registry is managed at `/configuration#routers`.  It lets operators add, edit, enable, disable, delete, fetch certificates for, and test MikroTik border routers.  The MikroTik action provider consumes enabled routers, but it ships dark behind dry-run posture until the approval UI slice enqueues action work.

Router credentials are stored encrypted in the database with AES-256-GCM.  The encryption key comes from the mounted secret file `viegard-router-credentials-key`, whose content must be base64 for exactly 32 random bytes.  The deploy script creates it when missing during both install and upgrade.  Replacing this file is key rotation, and it invalidates stored router credentials; re-enter each router password in the UI after rotating it.  Each credential is also bound to the router id, base URL, username, and transport mode (D-0070), so changing any of those on a router requires re-entering its password.  Credentials written by earlier versions are upgraded to the bound format automatically when the admin service starts.

RouterOS 7.24.2 live verification on 2026-09-16 showed the dedicated group needs `read`, `write`, `api`, and `rest-api`.  The `rest-api` policy alone is not sufficient; RouterOS also requires `api` for REST calls.  Source-restrict the dedicated user to the Viegard host:

```routeros
/user group add name=viegard policy=read,write,api,rest-api
/user add name=viegard group=viegard address=192.0.2.10/32 comment="Viegard action provider" password=<strong-unique>
```

The RouterOS `www` service must be enabled because REST is served by that service:

```routeros
/ip service enable www
```

Verify the least-privilege path from the Viegard host with curl.  Omitting the colon after the username makes curl prompt for the password instead of placing it in shell history:

```bash
curl -u viegard http://<router>/rest/ip/firewall/address-list
```

The response should be a JSON array.  Prove the source restriction by running the same curl command from a non-Viegard host and observing that RouterOS rejects the request.

Viegard bans are timed dynamic RouterOS address-list entries in the fixed `viegard-banned` list.  PostgreSQL `active_bans` rows are the source of truth, and the actions role reconciles enabled routers automatically within the configured reconciliation interval (`Viegard__Actions__ReconciliationInterval`, default 5 minutes).  If a router reboot clears dynamic entries, Viegard re-applies unexpired bans with the remaining time.  The `viegard-banned` list is Viegard-owned: manual entries added to that list on a router are removed during reconciliation when no active-ban row exists.  Other address lists are not touched.  Firewall rules that consume the list are a one-time operator setup and are never created or changed by Viegard.

Example operator-applied rules, with placeholder interface names:

```routeros
/ip firewall filter add chain=input in-interface=<wan-interface> src-address-list=viegard-banned action=drop comment="Drop Viegard banned sources to router"
/ip firewall filter add chain=forward in-interface=<wan-interface> src-address-list=viegard-banned action=drop comment="Drop Viegard banned forwarded traffic"
```

### Enabling enforcement

The default posture keeps network actions in dry-run mode.  The posture flags (dry-run, manual approval mode, emergency stop) are managed on `/configuration#posture`: the first maintenance-role startup seeds a settings row from the `Viegard__Policy__Posture__*` environment values, and the row is database-owned from then on, so the environment values act only as seeds for new deployments.  Disabling dry-run means approved MikroTik ban and unban actions update the `active_bans` source of truth and call every enabled router instead of recording planned calls only; the save requires step-up verification plus typing `ENFORCE` into the confirmation box, because it is the switch that makes bans real.  The decision detail page surfaces the current dry-run posture beside the Approve button so operators can see whether a review will ban anything.

Before disabling dry-run, confirm:

- The router list is complete, enabled as intended, and each router passes the built-in connectivity test.
- Protected ranges have been reviewed for the deployment.
- Policy thresholds have been reviewed after dry-run calibration.
- At least one dry-run approval has been exercised end to end, including the `/bans` recent-action view and unban path.

Manual approval mode keeps every ban behind operator approval regardless of dry-run posture, and wins over dry-run in the decision overlay so approvals can be exercised before enforcement is enabled.  Disabling dry-run does not enable unattended bans while manual approval remains on.  Emergency stop refuses all action execution and ban reconciliation until lifted.  Posture changes reach the policy engine, action dispatch, and reconciliation within moments through database notifications with a polling fallback; instances running older builds keep using their environment posture until upgraded.

### Ingestion filters

Ingestion filters suppress selected high-volume event kinds before they become normalized events.  The first maintenance-role startup seeds MDaemon `SessionLine` and `Other` as suppressed, using insert-if-missing semantics so later admin UI edits are not overwritten.  Operators can review and change the matrix at `/configuration#ingestion` after step-up verification.

Suppression only affects normalized event emission, queueing, and correlation input.  Raw observations still store every source payload for forensic review.  Changes are published through PostgreSQL notifications with a polling fallback, so current sources-role instances pick them up within moments; instances running an older build ignore ingestion filters until upgraded and continue emitting everything.

Example policy values from D-0035:

```bash
Viegard__Host__Roles__9=maintenance
Viegard__Retention__RawObservationsDays=30
Viegard__Retention__EventsDays=90
Viegard__Retention__IncidentsDays=180
Viegard__Retention__ClassificationsDays=180
Viegard__Retention__DecisionsDays=180
Viegard__Retention__ActionsDays=180
Viegard__Retention__AuditRecordsDays=365
Viegard__Retention__DeadLetteredQueueMessagesDays=30
Viegard__Retention__ExpiredAdminSessionsDays=30
```

**Upgrading an existing deployment** that already migrated into `public`: the simplest path while the data is still expendable is to reset.  If any rows are worth keeping (for example, captured bot-signature events), export them first:

```bash
# Optional: keep selected rows before the reset.
docker compose exec viegard-db pg_dump -U viegard -d viegard \
    --table=public.normalized_events --data-only > /root/keep-events.sql

docker compose stop viegard-pipeline viegard-admin
docker compose exec viegard-db psql -U viegard -d viegard \
    -c 'DROP SCHEMA public CASCADE; CREATE SCHEMA public;'
docker compose up -d          # migrations re-run into the configured schema
```

Rows exported this way can be replayed into the new schema with `psql` after editing the `SET search_path` / table references, or simply kept as an archive.

## 3. Verify

```bash
docker compose ps                       # four services up; viegard-db healthy
curl http://127.0.0.1:8080/healthz     # admin liveness
docker compose logs -t --tail 30 viegard-pipeline
```

A clean pipeline boot logs: roles (`sources, correlation, classification, policy, actions`, plus `maintenance` when retention is enabled), `Ingestion worker: no data sources configured; idle` (sources ship disabled), correlation/classification/policy workers started, and the queue telemetry publisher.  The shipped posture is dry-run ON, all action providers OFF (D-0027): the stack can observe and decide, but cannot act.

## 4. Prove the backup with a restore drill (do this first)

The `viegard-db-backup` sidecar writes a custom-format `pg_dump` to `backups/postgres/` at every container start and then every 24 hours (14-day retention).  **A backup that has never been restored is a hope, not a backup**: the time to discover a broken dump, a bad format flag, or a permissions problem is now, with a throwaway database, not during an incident with your audit history on the line.  Run this drill immediately after first deployment, and again once real data has accumulated:

```bash
ls -lh backups/postgres/                # dump exists and is non-trivial in size

docker compose exec viegard-db createdb -U viegard restore_drill
docker compose exec viegard-db pg_restore -U viegard -d restore_drill \
    /dev/stdin < backups/postgres/viegard-*.dump
docker compose exec viegard-db psql -U viegard -d restore_drill -c '\dt'   # tables present
docker compose exec viegard-db dropdb -U viegard restore_drill
```

If `pg_restore` completes and `\dt` lists the Viegard tables, the dump is provably restorable.  (With multiple dumps present, replace the glob with one specific file.)

Disaster-recovery posture (D-0024): the dumps live on the VM disk, so they ride the host's regular VM-image backups; worst-case data loss is bounded by the daily dump cadence.

**Backup file protection:** dumps carry everything the database holds, which once mail ingestion is live includes full message bodies and your security event history.  The sidecar writes them mode 600 (root-owned) via `umask 077`, and the directory should be `700` (step 1).  If you deployed before this hardening, tighten existing files: `chmod 700 backups/postgres && chmod 600 backups/postgres/*.dump`.

## 5. Enable data sources

Sources ship disabled; enable them deliberately, one at a time.

- **SWAG/nginx syslog:** see [swag-syslog-setup.md](swag-syslog-setup.md).  Set `Viegard__Sources__Syslog__Enabled`, the fail-closed `AllowedSources` list, and publish `5514/udp` in your compose copy; firewall the port to the SWAG host.
- **IMAP accounts:** add entries under `Viegard__Sources__Imap__Accounts__*` with a password secret file per account (`PasswordSecretName`).
- **MDaemon logs:** runs as a satellite pipeline instance on the mail host (D-0025).  Create the per-host database role in **Configuration** -> **Satellites**, then paste the one-time password into the Windows installer; see [satellite-windows.md](satellite-windows.md).

## Admin interface exposure and authentication

The admin interface uses local accounts, cookie authentication, server-side revocable sessions, mandatory TOTP, optional WebAuthn security keys, and recovery codes.  WebAuthn requires HTTPS in browsers except for localhost development.

### Browser support

The admin UI targets evergreen browsers: Chrome/Edge 114+, Firefox 125+, and Safari 17+ (all current since mid-2024).  The newest platform features it relies on are the HTML popover API (step-up overlay; older browsers fall back to a plain link to the account page's step-up section) and CSS `:has()` (account-page section switching; without it, sections remain visible together but stay fully functional).  Everything else is long-baseline HTML and CSS; the only client scripts are the first-party WebAuthn bridge and the 30-second status poll, both plain `fetch`.

### Bootstrap flow

Create the bootstrap password secret before the first admin startup:

```bash
openssl rand -base64 32 | tr -d '\n' > secrets/viegard-admin-bootstrap-password
chown 1654 secrets/viegard-admin-bootstrap-password
chmod 400 secrets/viegard-admin-bootstrap-password
```

When no `admin_users` rows exist, the admin service creates `Viegard__Admin__Bootstrap__Username` (default `admin`) from that secret.  The first login forces a password change, then TOTP enrollment with a manual base32 secret and otpauth URI (the server issues the secret and holds it in a short-lived protected cookie; a secret posted by the browser is ignored).  Repeated second-factor failures lock the account with a growing delay that a correct password does not reset; apply the AddSecondFactorFailedCount migration before deploying.  Recovery codes are shown once after enrollment or regeneration.  Store them outside Viegard.

If the bootstrap secret is missing and no users exist, the host stays up but the UI remains locked.  Add the secret and restart the admin service.

### WebAuthn security keys

WebAuthn is configured under `Viegard__Admin__WebAuthn__*`.  In loopback development, Viegard defaults to relying party ID `localhost` and origin `http://localhost:8080`.  In `direct` or `proxy` exposure, set both values explicitly before enrolling keys:

```yaml
Viegard__Admin__WebAuthn__RelyingPartyId: viegard.example.com
Viegard__Admin__WebAuthn__Origins__0: https://viegard.example.com
```

The relying party ID must be the public host name that browsers see, not a URL.  The origin must exactly match the browser origin, including scheme and non-default port if one is used.  Changing the relying party ID invalidates all enrolled keys because browsers scope credentials to that ID.

Enrollment is available from **Account -> Security keys** after a fresh step-up verification.  Give the key an operator label, press **Enroll security key**, and follow the browser prompt.  Sign-in and step-up can then use **Use security key** when the account has at least one enrolled credential.

Viegard requests WebAuthn attestation conveyance `none`.  In this self-hosted model, the operator enrolls their own keys, and collecting attestation metadata would add device-identifying data without changing the trust decision.

Browsers require WebAuthn on a secure context.  Use HTTPS for real deployments, including VPN-only deployments; localhost is the only HTTP exception.

### Exposure modes

Mode | Configuration | Notes
-----|---------------|------
`loopback` | `Viegard__Admin__Exposure=loopback` | Default.  The operator must keep the published port bound to loopback only, for example `127.0.0.1:8080:8080`.
`direct` | `Viegard__Admin__Exposure=direct` plus `Viegard__Admin__Tls__CertificatePath` and `KeyPath` | Kestrel loads mounted PEM files and exposes HTTPS directly.  A dedicated public IP with router dst-nat of 80/443 to the Viegard host is the reference topology.
`proxy` | `Viegard__Admin__Exposure=proxy` plus `Viegard__Admin__Proxy__TrustedNetworks__*` | Use only with a trusted TLS-terminating proxy.  Trusted networks are fail-closed: an empty list is a startup error.

For `direct` mode, mount the PEM pair readable by the container user: the certificate directory must be traversable (`chmod 755`) and the files owned by UID 1654 with mode 400.  A `umask 077` shell (recommended for the secrets steps) creates `700` directories, which make the files invisible to the container; the startup error "requires readable ... PEM files" is the symptom.  With Let's Encrypt via host certbot, a deploy hook keeps the copies fresh and restarts the admin container:

```bash
mkdir -p deploy/certs && chmod 755 deploy/certs
cat > /etc/letsencrypt/renewal-hooks/deploy/viegard.sh <<'EOF'
#!/bin/sh
set -e
D=/etc/letsencrypt/live/<your-admin-host>
T=/opt/viegard-sentinel/deploy/certs
cp -L "$D/fullchain.pem" "$T/admin.crt"
cp -L "$D/privkey.pem"  "$T/admin.key"
chown 1654:1654 "$T/admin.crt" "$T/admin.key"
chmod 400 "$T/admin.crt" "$T/admin.key"
cd /opt/viegard-sentinel/deploy && docker compose restart viegard-admin
EOF
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/viegard.sh
```

If port 80 on the dedicated address is occupied or NAT-translated, certbot standalone accepts `--http-01-address <dedicated-ip> --http-01-port <port>`; the public side of the challenge is always port 80.  Remember that adding the certs volume to an existing deployment requires `docker compose up -d viegard-admin` (recreate), not `restart`.

Verify the full renewal chain at any time with `certbot renew --dry-run --run-deploy-hooks` (staging validation plus real hook execution; the admin container restarts briefly).  Certificate renewal and rotation into the container is otherwise fully automated by the certbot systemd timer and the deploy hook (D-0034); no in-process ACME client is required.

Prefer a self-hosted VPN such as WireGuard for routine access.  Opening `AllowedSources` to `0.0.0.0/0` exposes the admin login to the internet and should be a deliberate exception, not the default.

### AllowedSources

`Viegard__Admin__AllowedSources__*` accepts bare IP addresses or CIDR ranges and uses the same semantics as syslog CIDR matching.  Empty list means loopback only.  Requests outside loopback and the configured ranges receive HTTP 403 with no body details and a warning log entry with sanitized values.

### Session and IP binding options

Setting | Default | Meaning
--------|---------|--------
`Viegard__Admin__Auth__AbsoluteLifetime` | `14.00:00:00` | Maximum session age.  Validation rejects values above 30 days.
`Viegard__Admin__Auth__IdleTimeout` | `48:00:00` | Session expires when not seen for this interval.
`Viegard__Admin__Auth__IpBindingMode` | `strict` | `strict` requires exact IP match, `subnet` accepts `/24` IPv4 or `/64` IPv6 movement, and `log-only` records mismatches without rejecting.
`Viegard__Admin__Auth__StepUpValidity` | `00:05:00` | How long a TOTP step-up remains valid for sensitive account actions.

## Firewalling the syslog port

**Docker bypasses the host firewall for published ports.**  Traffic to a published container port flows through Docker's NAT/forward chains, not the `INPUT` chain that tools like ufw manage: a `ufw deny 5514` is silently ineffective.  Docker's sanctioned filtering hook is the `DOCKER-USER` chain, which Docker creates and never flushes.

Restrict UDP 5514 to a single sender:

```bash
sudo iptables -I DOCKER-USER -p udp --dport 5514 ! -s 192.0.2.10 -j DROP
```

Or to private ranges, if many LAN hosts will send syslog:

```bash
sudo iptables -I DOCKER-USER -p udp --dport 5514 -s 192.168.0.0/16 -j RETURN
sudo iptables -I DOCKER-USER -p udp --dport 5514 -s 172.16.0.0/12 -j RETURN
sudo iptables -I DOCKER-USER 3 -p udp --dport 5514 -j DROP
```

Persist across reboots:

```bash
sudo apt install iptables-persistent
sudo netfilter-persistent save        # after any rule change
```

**Bind address.**  The listener binds `Viegard__Sources__Syslog__ListenAddress`, which defaults to `0.0.0.0` (all interfaces inside the container); the host-level exposure is decided by the published port.  To reduce the surface, publish the port on one host address (for example `192.0.2.20:5514:5514/udp`) or set `ListenAddress` to a specific interface address.

**Dedicated VLAN.**  Place the syslog sender and the Viegard host on a dedicated management or logging VLAN, and allow UDP 5514 only between them.  UDP source addresses are not authenticated, so network-layer isolation is the control that prevents a hostile host from injecting log lines.  Viegard also bounds the damage: the allowlist, the datagram size cap (`MaxDatagramBytes`, default 8192), the per-source rate cap (`MaxDatagramsPerSourcePerSecond`, default 500), and canonical IP parsing of every nginx log line (malformed addresses are dropped and counted, D-0083).  A shared-token option was considered and not added (D-0083).

Notes:

- This is defense-in-depth layer two.  Layer one is Viegard's own fail-closed source allowlist (`AllowedSources`), which drops and counts non-allowlisted datagrams before any parsing.  Skipping the firewall rule leaves integrity intact but exposes the socket to floods (kernel-buffer pressure can drop legitimate datagrams) and widens reachable surface.
- Neither layer defeats on-LAN source spoofing; both trust the claimed source address.  Anti-spoofing belongs to the network layer (router/switch controls).
- `172.16.0.0/12` includes Docker's own container networks; allowing it means containers on this host can send syslog too.  Decide deliberately.
- The admin port needs no rule here: it binds to `127.0.0.1` on the host and is not reachable through the Docker forward path.
- Host services that are not Docker-published (e.g., SSH) hit `INPUT` normally; ufw or plain nftables work fine for those.

## Firewalling and securing PostgreSQL for satellites

PostgreSQL has no published port by default.  When Windows satellites need it (D-0025), three controls are **required** before `5432/tcp` is published; none is optional:

1. **Firewall.**  Docker bypasses the host firewall for published ports, so restrict `5432/tcp` in the `DOCKER-USER` chain to the satellite addresses (and any administration workstations), with the drop rule last:

   ```bash
   sudo iptables -I DOCKER-USER 1 -p tcp --dport 5432 -s 192.0.2.21 -j RETURN
   sudo iptables -I DOCKER-USER 2 -p tcp --dport 5432 -s 192.0.2.22 -j RETURN
   sudo iptables -I DOCKER-USER 3 -p tcp --dport 5432 -j DROP
   sudo netfilter-persistent save
   ```

2. **Server TLS.**  Set `ssl = on` with `ssl_cert_file` and `ssl_key_file` on the PostgreSQL server, using a certificate whose name matches what the satellites connect to.  Satellites connect with `SslMode` `VerifyFull` (D-0062).
3. **`hostssl`-only `pg_hba.conf` lines for satellite roles.**  Allow each `viegard_sat_` role with `hostssl ... scram-sha-256` from its own address and add a `hostnossl ... reject` line for the same role.  Do not add `host` (any-transport) lines for satellite roles.

The full procedure, the `pg_hba.conf` lines, and the satellite-side installer options are in [satellite-windows.md](satellite-windows.md).

### Database connection TLS settings

Setting | Default | Meaning
--------|---------|--------
`Viegard__Database__SslMode` | unset | One of `Disable`, `Allow`, `Prefer`, `Require`, `VerifyCA`, `VerifyFull`.  When unset: `Prefer` for loopback hosts and the compose service name `viegard-db`, otherwise `VerifyFull`.  `Disable`, `Allow`, and `Prefer` are rejected at startup for any other host.
`Viegard__Database__RootCertificate` | unset | Path to a PEM root certificate used to validate the server certificate.  Requires `VerifyCA` or `VerifyFull`.

The default Docker Compose example sets `Viegard__Database__SslMode: Disable` on the pipeline and admin containers, because they reach the `viegard-db` container over the private compose network and the traffic does not leave the host.  If you point the pipeline or admin at a database on another host, remove that line (or choose `VerifyFull`), enable server TLS, and set `Viegard__Database__RootCertificate` when the server certificate does not chain to a root the container trusts.  The unset default fails closed: a remote host without TLS or a matching certificate cannot connect.

## Operational notes

- `docker compose logs` keeps the container's full history; use `--since`/`-t` to separate fresh entries from old ones after a fix.
- Keep `Logging__LogLevel__Microsoft.EntityFrameworkCore: Warning` (in the example) so SQL statement logging stays quiet; noisy always-on errors train operators to ignore logs.
- Foreground `docker compose up` stops the stack on Ctrl-C; use `-d` for anything you want to survive the terminal.
- Benign startup warnings: `Overriding HTTP_PORTS ... Binding to values defined by URLS` (explicit `ASPNETCORE_URLS` supersedes the image default) and Postgres listening on IPv6 inside the compose network (nothing is published beyond admin's localhost 8080).
- The admin container's `No XML encryptor configured` warning is expected for now: keys persist to a permission-protected volume; encrypting them at rest is deliberately deferred to the admin-authentication work (TODO.md).
