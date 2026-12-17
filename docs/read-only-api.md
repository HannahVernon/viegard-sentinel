# Read-only API

Viegard exposes a read-only JSON API (D-0040) so trusted automation can
inspect platform state without an interactive session.  Every endpoint is
GET-only: nothing on this surface can change state, and app-password
principals can never satisfy the step-up gate that guards mutations.

## Authentication

Create an app password on **/account → App passwords** (step-up required).
The token is shown exactly once.  Send it as a bearer token:

```
curl -H "Authorization: Bearer viegard_ro_..." https://viegard.example.com/api/v1/decisions
```

Interactive cookie sessions can also call these endpoints.  Requests are
subject to the same source-address allowlist as the rest of the admin
interface, and tokens expire after the configured lifetime (90 days by
default) or on revocation from the account page.

### Restricting a token to source networks

The create form has an optional **Allowed networks** field.  Enter up to 16 IP
addresses or CIDR ranges separated by commas, spaces, or semicolons, for
example 192.0.2.10, 198.51.100.0/24 or 2001:db8::/32.  A malformed entry,
such as a prefix length out of range, is rejected and no token is created.

When a token has allowed networks, the request is authenticated only if the
connection's remote address falls inside one of them.  The address is the one
resolved by the admin service's forwarded-headers configuration: behind a
trusted reverse proxy it is the client address taken from the forwarded
header, and otherwise it is the direct peer address.  A missing address, an
address outside every range, or a stored entry that cannot be read is
rejected (fail closed), and the rejection is logged with the reason
source address not allowed for token.  IPv4-mapped IPv6 addresses are
compared as IPv4.

Tokens created without allowed networks accept any source that passes the
admin allowlist, as before.  The networks are fixed at creation and shown on
the account page; to change them, revoke the token and create a new one.
Creation is audited, and the audit record lists the networks.

## Endpoints

Path | Returns
-----|--------
`GET /api/v1/events` | Normalized events (payloads carry a `$payloadType` discriminator)
`GET /api/v1/events/{id}` | One event
`GET /api/v1/incidents` | Incidents
`GET /api/v1/incidents/{id}` | One incident
`GET /api/v1/decisions` | Policy decisions
`GET /api/v1/decisions/{id}` | One decision with its classification embedded
`GET /api/v1/classifications/{id}` | One classification
`GET /api/v1/advisor/summary` | Local-model advisor configuration (enabled, endpoint, model, temperature, timeout, invocation band, clamp deltas, response cache enabled/TTL, ensemble enabled, second model endpoint/model, settings version), per-category `categoryOverrides`, `activePromptTemplate`, and outcome counts, cache hits, escalation rate, failures, and latency over 1h/24h/7d/all-time windows
`GET /api/v1/advisor/consults` | Local-model advisor consult records (append-only observability rows, including nullable ensemble detail)
`GET /api/v1/advisor/consults/{id}` | One advisor consult record
`GET /api/v1/advisor/consults/{id}/prompt` | The prompt rebuilt for a consult, as JSON or plain text with `?format=text`.  Uses the recorded template version and delta settings and the incident's current evidence and events; 404 when none was built or the incident or template is gone
`GET /api/v1/advisor/consults/by-classification/{id}` | The advisor consult recorded for a classification, if any
`GET /api/v1/audit` | Audit ledger records
`GET /api/v1/bans` | Active bans and the 50 most recent ban actions
`GET /api/v1/instances` | Registered instances with deployed version and commit, roles, host, queues reported, last telemetry capture, and staleness light
`GET /api/v1/classifier/settings` | Deterministic classifier tunables (score controls plus the count-aware repeat-confidence terms), with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/policy/thresholds` | Policy review/action confidence and action minimum severity, with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/burst/settings` | Rate-based burst-detection controls (global and auth-failure signal enables, threshold, window seconds, cooldown seconds, action-eligible flag), with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/coalescing/settings` | Incident-coalescing controls (enabled, settle window seconds, max coalesce window seconds), with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/session-security/settings` | Session-security controls (step-up validity seconds, resume-stash TTL seconds), with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/doh/settings` | DoH server-blocklist controls (master switch, primary/secondary feed URLs, address-list name, fetch interval, probe enable/FQDN/token-set/path/timeout/concurrency/interval, apply-to-routers), with `version`, `updatedAt`, `updatedBy`, and a `seeded` flag; falls back to code options until the row is seeded
`GET /api/v1/doh/proposals` | Latest DoH reconciliation proposal snapshot (per-router add/remove/comment-update address lists), or nulls when no cycle has run
`GET /api/v1/doh/probes/summary` | DoH probe-outcome counts for the two most recent cycles (`current`, `prior`, and per-category `deltas`), or nulls when no cycle has run
`GET /status/queues` | Queue and instance health (display-formatted)
`GET /status/upgrades` | Recent host upgrade commands (display-formatted)
`GET /status/bans` | Bans (display-formatted for the live UI)

## List parameters

Parameter | Meaning
----------|--------
`take` | Page size, 1-200 (default 50)
`cursor` | Keyset cursor; use `nextCursor` from the previous page
`q` | Text search (`term "a phrase" OR other -exclude`)
`sort`, `dir` | Column key and `asc`/`desc`; same keys as the UI list pages
`state` | Incidents only: incident state name
`outcome` | Decisions only: decision outcome name (for example `RequireApproval`)
`minSeverity`, `maxSeverity` | Decisions only: classification severity bounds (1-10)
`unreviewed` | Decisions only: `1` restricts to unreviewed decisions
`stage` | Audit only: pipeline stage name
`outcome` | Advisor consults also accept an outcome name (`Escalated`, `DeEscalated`, `NoChange`, `ProviderFailed`, `InvalidOutput`, `SkippedOutOfBand`)

List responses share one shape:

```json
{ "items": [ ... ], "nextCursor": "guid-or-null", "totalCount": 123, "preceding": 0 }
```

Timestamps are ISO 8601 (UTC), enums are strings.  A text search that
exceeds the shared search budget answers `408` with an explanatory `error`
field; unknown ids answer `404`.

`GET /api/v1/advisor/summary` returns `categoryOverrides` as an array of
per-category advisor override rows.  Each row includes `category`,
nullable `enabled`, nullable invocation-band and clamp fields, `version`,
and `updatedAt`; null override fields inherit the global configuration.

The summary `configuration` object includes `responseCacheEnabled`,
`responseCacheTtlHours`, `ensembleEnabled`, `secondModelEndpoint`, and
`secondModel`.  Each window includes `cacheHits`, counted from consult
records where the real outcome remains `Escalated` or `NoChange` and
`servedFromCache` is true.

Advisor consult records include `ensembleDetail` when the consult used the
two-model ensemble.  The detail contains the applied `rule` (`average`) and
one row per model with `modelId`, `endpoint`, nullable `severity`, nullable
`confidence`, and `valid`; it is `null` for non-ensemble consults.

The same response includes `activePromptTemplate` with `templateId`, `revision`, and `createdAt` for the active database prompt revision, or `null` before the prompt seed exists.

`GET /api/v1/instances` returns `{ generatedAt, worstLight, instances }`.  Each
instance row mirrors the Admin UI Instances view: `instanceId`, full `version`
and `commitSha` (nullable), a nine-character `shortCommit` label, `roles`,
`hostName`, nullable `upgradeTarget`, `startedAt`, `reportedAt`, the
`queuesReported` array, nullable `lastCapturedAt`, and a `stalenessLight`
traffic-light value (`Green`/`Amber`/`Red`, or `null` for a registry-only row
with no queue telemetry).  The commit fields are the deployed-commit signal
used for deployment verification.

`GET /api/v1/classifier/settings` returns `scoreForFullConfidence`,
`severityPerScorePoint`, `blockRecommendationScore`, `repeatConfidenceMinEvents`,
`repeatConfidenceCoefficient`, `repeatConfidenceBonusCap`, plus `version`,
`updatedAt`, `updatedBy`, and `seeded`.  When `seeded` is `false` the values are
the code-defined `ClassifierOptions` fallback, `version` is `0`, and `updatedAt`
and `updatedBy` are `null`; once an operator saves on `/configuration` (or the
maintenance role seeds the row) the values, version, and last-writer reflect the
`classifier_settings` row.

`GET /api/v1/policy/thresholds` returns `reviewConfidence`, `actionConfidence`,
and `actionMinSeverity`, plus `version`, `updatedAt`, `updatedBy`, and `seeded`,
with the same fallback semantics as the classifier settings endpoint against the
`policy_threshold_settings` row.

`GET /api/v1/burst/settings` returns `globalEnabled`, `authFailureEnabled`,
`authFailureThreshold`, `authFailureWindowSeconds`, `authFailureCooldownSeconds`,
and `authFailureActionEligible`, plus `version`, `updatedAt`, `updatedBy`, and
`seeded`.  When `seeded` is `false` the values are the code-defined
`BurstDetectionOptions` fallback, `version` is `0`, and `updatedAt` and
`updatedBy` are `null`; once an operator saves on `/configuration` (or the
maintenance role seeds the row) the values, version, and last-writer reflect the
`burst_detection_settings` row.

`GET /api/v1/coalescing/settings` returns `enabled`, `settleWindowSeconds`, and
`maxCoalesceWindowSeconds`, plus `version`, `updatedAt`, `updatedBy`, and
`seeded`.  When `seeded` is `false` the values are the code-defined
`IncidentCoalescingOptions` fallback, `version` is `0`, and `updatedAt` and
`updatedBy` are `null`; once an operator saves on `/configuration` (or the
maintenance role seeds the row) the values, version, and last-writer reflect the
`incident_coalescing_settings` row.

`GET /api/v1/session-security/settings` returns `stepUpValiditySeconds` and
`resumeStashTtlSeconds`, plus `version`, `updatedAt`, `updatedBy`, and `seeded`.
When `seeded` is `false` the values are the code-defined `SessionSecurityOptions`
fallback, `version` is `0`, and `updatedAt` and `updatedBy` are `null`; once an
operator saves on `/configuration#session-security` (or the admin API seeds the
row on startup) the values, version, and last-writer reflect the
`session_security_settings` row.  `stepUpValiditySeconds` is how long a step-up
verification stays fresh (each verified action renews the window);
`resumeStashTtlSeconds` is how long a step-up-gated action captured on a failed
gate waits to be replayed after the operator completes verification.

`GET /api/v1/doh/probes/summary` returns `current`, `prior`, and `deltas`.  Each
of `current` and `prior` is `{ generatedAt, total, unprobed, confirmed,
respondedNonCompliant, refused, timeout, refusedByHttpStatus }`, where
`refusedByHttpStatus` is an array of `{ httpStatus, count }` ordered by count
descending (`httpStatus` is `null` for a transport-level refusal with no HTTP
response).  `total` counts probed addresses only; feed CIDR ranges are never
probed and carry no probe record.  `deltas` is `{ total, unprobed, confirmed,
respondedNonCompliant, refused, timeout }`, each the current cycle minus the
prior cycle.  `prior` and `deltas` are `null` until a second cycle completes, and
all three are `null` until the first cycle runs.  "Prior" is the previous
completed probe cycle; an on-demand probe-now cycle counts as a run.
