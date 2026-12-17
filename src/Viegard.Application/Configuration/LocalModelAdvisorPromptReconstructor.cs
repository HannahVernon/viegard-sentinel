using System.Globalization;
using Viegard.Application.Classifiers;
using Viegard.Application.Inference.Prompts;
using Viegard.Application.Stores;

namespace Viegard.Application.Configuration;

public enum AdvisorPromptReconstructionStatus
{
    Reconstructed,
    ConsultNotFound,
    PromptNotRecorded,
    IncidentNotFound,
    TemplateNotFound,
}

public sealed record AdvisorPromptReconstruction(
    AdvisorPromptReconstructionStatus Status,
    string? Prompt = null,
    string? TemplateVersion = null,
    string? ModelId = null);

/// <summary>
/// Rebuilds the prompt for a recorded advisor consult.  The template revision and the two delta
/// settings come from the consult record.  The incident evidence and events are read from the
/// stores as they are now, so an incident that gained events since the consult yields a longer
/// untrusted-data section.  The data-block boundary token is random on each rebuild.
/// </summary>
public sealed class LocalModelAdvisorPromptReconstructor(
    ILocalModelAdvisorConsultStore consults,
    IIncidentStore incidents,
    IEventStore events,
    ILocalModelAdvisorPromptTemplateStore promptTemplates)
{
    private const string RevisionMarker = "#r";
    private readonly PromptAssembler _assembler = new();

    public async Task<AdvisorPromptReconstruction> ReconstructAsync(Guid consultId, CancellationToken cancellationToken = default)
    {
        var consult = await consults.GetByIdAsync(consultId, cancellationToken).ConfigureAwait(false);
        if (consult is null)
        {
            return new AdvisorPromptReconstruction(AdvisorPromptReconstructionStatus.ConsultNotFound);
        }

        if (consult.PromptTemplateVersion is not { } templateVersion
            || consult.PromptMaxSeverityDelta is not { } maxSeverityDelta
            || consult.PromptMaxConfidenceDelta is not { } maxConfidenceDelta)
        {
            return new AdvisorPromptReconstruction(AdvisorPromptReconstructionStatus.PromptNotRecorded);
        }

        var incident = await incidents.GetAsync(consult.IncidentId, cancellationToken).ConfigureAwait(false);
        if (incident is null)
        {
            return new AdvisorPromptReconstruction(AdvisorPromptReconstructionStatus.IncidentNotFound, TemplateVersion: templateVersion);
        }

        var template = await ResolveTemplateAsync(templateVersion, cancellationToken).ConfigureAwait(false);
        if (template is null)
        {
            return new AdvisorPromptReconstruction(AdvisorPromptReconstructionStatus.TemplateNotFound, TemplateVersion: templateVersion);
        }

        var variables = await AdvisoryIncidentClassifier.BuildPromptVariablesAsync(
            consult.Category,
            consult.BaseSeverity,
            consult.BaseConfidence,
            maxSeverityDelta,
            maxConfidenceDelta,
            incident,
            events,
            cancellationToken).ConfigureAwait(false);

        return new AdvisorPromptReconstruction(
            AdvisorPromptReconstructionStatus.Reconstructed,
            _assembler.Assemble(template, variables),
            templateVersion,
            consult.ModelId);
    }

    private async Task<PromptTemplate?> ResolveTemplateAsync(string templateVersion, CancellationToken cancellationToken)
    {
        var markerIndex = templateVersion.LastIndexOf(RevisionMarker, StringComparison.Ordinal);
        if (markerIndex < 0)
        {
            return string.Equals(templateVersion, LocalModelAdvisorPrompt.Template.Version, StringComparison.Ordinal)
                ? LocalModelAdvisorPrompt.Template
                : null;
        }

        if (!int.TryParse(
                templateVersion.AsSpan(markerIndex + RevisionMarker.Length),
                NumberStyles.None,
                CultureInfo.InvariantCulture,
                out var revisionNumber))
        {
            return null;
        }

        var revisions = await promptTemplates
            .ListAsync(AdvisoryIncidentClassifier.PromptTemplateId, cancellationToken)
            .ConfigureAwait(false);
        return revisions.FirstOrDefault(r => r.Revision == revisionNumber)?.ToPromptTemplate();
    }
}
