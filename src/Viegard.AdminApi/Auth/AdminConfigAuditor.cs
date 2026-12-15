using System.Text.Json;
using Viegard.Actions.MikroTik;
using Viegard.Application.Audit;
using Viegard.Application.Classifiers;
using Viegard.Application.Configuration;
using Viegard.Application.Policy;
using Viegard.Application.Retention;
using Viegard.Domain;
using Viegard.Domain.Audit;
using Viegard.Domain.Configuration;
using Viegard.Domain.Decisions;

namespace Viegard.AdminApi.Auth;

public sealed class AdminConfigAuditor(IAuditLedger auditLedger, ILogger<AdminConfigAuditor> logger)
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    public async ValueTask RecordSignatureWriteAsync(
        string action,
        string username,
        CustomSignature? before,
        CustomSignature? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var label = after?.Name ?? before?.Name ?? "unknown";
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: {action} custom signature '{label}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Action = action,
                    Username = username,
                    BeforeTerms = SignatureTerms(before),
                    AfterTerms = SignatureTerms(after),
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    private static IReadOnlyList<string>? SignatureTerms(CustomSignature? signature)
    {
        if (signature is null)
        {
            return null;
        }

        var terms = new List<string> { signature.Pattern };
        terms.AddRange(signature.AdditionalPatterns ?? []);
        return terms;
    }

    public async ValueTask RecordRetentionSettingsWriteAsync(
        string username,
        RetentionSettings? before,
        RetentionSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed retention settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "RetentionSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordJetPackFeedSettingsWriteAsync(
        string username,
        JetPackFeedSettings? before,
        JetPackFeedSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed JetPack allowlist settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "JetPackFeedSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordLocalModelAdvisorSettingsWriteAsync(
        string username,
        LocalModelAdvisorSettings? before,
        LocalModelAdvisorSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed local-model advisor settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "LocalModelAdvisorSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordLocalModelAdvisorCategoryBandWriteAsync(
        string username,
        string category,
        LocalModelAdvisorCategoryBand? before,
        LocalModelAdvisorCategoryBand? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed local-model advisor category override '{category}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "LocalModelAdvisorCategoryBandChanged",
                    Username = username,
                    Category = category,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }


    public async ValueTask RecordLocalModelAdvisorPromptTemplateWriteAsync(
        string username,
        string templateId,
        int revision,
        string action,
        LocalModelAdvisorPromptTemplateRevision? before,
        LocalModelAdvisorPromptTemplateRevision? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: {action} local-model advisor prompt template '{templateId}' revision {revision.ToString(System.Globalization.CultureInfo.InvariantCulture)}.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "LocalModelAdvisorPromptTemplateChanged",
                    Username = username,
                    TemplateId = templateId,
                    Revision = revision,
                    Action = action,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordLocalModelAdvisorInjectionPatternWriteAsync(
        string username,
        string action,
        LocalModelAdvisorInjectionPattern? before,
        LocalModelAdvisorInjectionPattern? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: {action} local-model advisor injection pattern.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "LocalModelAdvisorInjectionPatternChanged",
                    Username = username,
                    Action = action,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordIngestionFiltersWriteAsync(
        string username,
        string sourceType,
        IReadOnlyList<IngestionFilter> before,
        IReadOnlyList<IngestionFilter> after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed ingestion filters for {sourceType}.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "IngestionFiltersChanged",
                    Username = username,
                    SourceType = sourceType,
                    BeforeSuppressed = SuppressedKinds(before),
                    AfterSuppressed = SuppressedKinds(after),
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    private static IReadOnlyList<string> SuppressedKinds(IReadOnlyList<IngestionFilter> filters) =>
        filters
            .Where(filter => filter.Suppressed)
            .Select(filter => filter.EventKind)
            .Distinct(StringComparer.Ordinal)
            .Order(StringComparer.Ordinal)
            .ToList();

    public async ValueTask RecordPolicyThresholdSettingsWriteAsync(
        string username,
        PolicyThresholdSettings? before,
        PolicyThresholdSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed policy threshold settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "PolicyThresholdSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordClassifierSettingsWriteAsync(
        string username,
        ClassifierSettings? before,
        ClassifierSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed classifier settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "ClassifierSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordBurstDetectionSettingsWriteAsync(
        string username,
        Viegard.Application.Burst.BurstDetectionSettings? before,
        Viegard.Application.Burst.BurstDetectionSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed burst-detection settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "BurstDetectionSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordIncidentCoalescingSettingsWriteAsync(
        string username,
        Viegard.Application.Coalescing.IncidentCoalescingSettings? before,
        Viegard.Application.Coalescing.IncidentCoalescingSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed incident-coalescing settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "IncidentCoalescingSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordDohBlocklistSettingsWriteAsync(
        string username,
        Viegard.Application.Doh.DohBlocklistSettings? before,
        Viegard.Application.Doh.DohBlocklistSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed DoH blocklist settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "DohBlocklistSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordDohProbeRequestedAsync(
        string username,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin action by {username}: requested an immediate DoH probe cycle.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "DohProbeRequested",
                    Username = username,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordSessionSecuritySettingsWriteAsync(
        string username,
        Viegard.Application.Auth.SessionSecuritySettings? before,
        Viegard.Application.Auth.SessionSecuritySettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed session-security settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "SessionSecuritySettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordPolicyPostureSettingsWriteAsync(
        string username,
        PolicyPostureSettings? before,
        PolicyPostureSettings? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: changed policy posture settings.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "PolicyPostureSettingsChanged",
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordSatelliteRoleWriteAsync(
        string kind,
        string username,
        string roleName,
        string grantSummary,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: {kind} for satellite role '{roleName}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = kind,
                    Username = username,
                    RoleName = roleName,
                    GrantSummary = grantSummary,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordRouterWriteAsync(
        string kind,
        string username,
        MikroTikRouter? before,
        MikroTikRouter? after,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var label = after?.Name ?? before?.Name ?? "unknown";
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: {kind} for router '{label}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = kind,
                    Username = username,
                    Before = before,
                    After = after,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordRouterProbeAsync(
        string kind,
        string username,
        string routerName,
        string outcome,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config action by {username}: {kind} for router '{routerName}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = kind,
                    Username = username,
                    RouterName = routerName,
                    Outcome = outcome,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordHostUpgradeRequestedAsync(
        string username,
        string target,
        Guid commandId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: HostUpgradeRequested for target '{target}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Target = target,
                    CommandId = commandId,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordHostUpgradeCancelledAsync(
        string username,
        string target,
        Guid commandId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: HostUpgradeCancelled for target '{target}'.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Target = target,
                    CommandId = commandId,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordDecisionReviewAsync(
        string username,
        Guid decisionId,
        DecisionReviewOutcome verdict,
        string? ip,
        string? duration,
        Guid? actionId,
        string outcome,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin decision review by {username}: {verdict} decision {decisionId:N}.",
                SourceId = "admin:decisions",
                DecisionId = decisionId,
                ActionId = actionId,
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "DecisionReviewed",
                    Username = username,
                    DecisionId = decisionId,
                    Verdict = verdict.ToString(),
                    Ip = ip,
                    Duration = duration,
                    ActionId = actionId,
                    Outcome = outcome,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin decision review audit record.");
        }
    }

    public async ValueTask RecordDecisionBulkRejectAsync(
        string username,
        int maxSeverity,
        int rejectedCount,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin decision review by {username}: bulk-rejected {rejectedCount} unreviewed decisions at severity {maxSeverity} or below.",
                SourceId = "admin:decisions",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "DecisionBulkRejected",
                    Username = username,
                    MaxSeverity = maxSeverity,
                    RejectedCount = rejectedCount,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin decision bulk-reject audit record.");
        }
    }

    public async ValueTask RecordAppPasswordCreatedAsync(
        string username,
        Guid appPasswordId,
        string name,
        DateTimeOffset expiresAt,
        IReadOnlyList<string> allowedSourceNetworks,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = allowedSourceNetworks.Count == 0
                    ? $"Admin config write by {username}: created read-only app password '{name}'."
                    : $"Admin config write by {username}: created read-only app password '{name}' restricted to {allowedSourceNetworks.Count} source network(s).",
                SourceId = "admin:account",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "AppPasswordCreated",
                    Username = username,
                    AppPasswordId = appPasswordId,
                    Name = name,
                    ExpiresAt = expiresAt,
                    AllowedSourceNetworks = allowedSourceNetworks,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append app password creation audit record.");
        }
    }

    public async ValueTask RecordAppPasswordRevokedAsync(
        string username,
        Guid appPasswordId,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: revoked read-only app password {appPasswordId:N}.",
                SourceId = "admin:account",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "AppPasswordRevoked",
                    Username = username,
                    AppPasswordId = appPasswordId,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append app password revocation audit record.");
        }
    }

    public async ValueTask RecordAdminErrorsClearedAsync(
        string username,
        long removedCount,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin config write by {username}: cleared {removedCount} captured admin errors.",
                SourceId = "admin:config",
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "AdminErrorsCleared",
                    Username = username,
                    RemovedCount = removedCount,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin configuration audit record.");
        }
    }

    public async ValueTask RecordUnbanAsync(
        string username,
        string ip,
        Guid decisionId,
        Guid actionId,
        string outcome,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await auditLedger.AppendAsync(new AuditRecord
            {
                Id = ViegardId.New(),
                Timestamp = DateTimeOffset.UtcNow,
                Stage = PipelineStage.Admin,
                Summary = $"Admin ban action by {username}: remove-ban for {ip}.",
                SourceId = "admin:bans",
                DecisionId = decisionId,
                ActionId = actionId,
                DetailJson = JsonSerializer.Serialize(new
                {
                    Kind = "UnbanRequested",
                    Username = username,
                    Ip = ip,
                    DecisionId = decisionId,
                    ActionId = actionId,
                    ProviderId = MikroTikBanActionProvider.MikroTikProviderId,
                    OperationId = MikroTikBanActionProvider.RemoveBanOperationId,
                    Outcome = outcome,
                }, JsonOptions),
            }, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            logger.LogError(ex, "Failed to append admin unban audit record.");
        }
    }
}
