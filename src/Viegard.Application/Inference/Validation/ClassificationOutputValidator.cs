using System.Text.Json;

namespace Viegard.Application.Inference.Validation;

/// <summary>The direction of change the model proposes relative to the base classification.</summary>
public enum AdvisorVerdict
{
    Raise,
    Hold,
    Lower,
}

/// <summary>Successfully validated classification fields from model output.</summary>
public sealed record ValidatedClassificationOutput
{
    /// <summary>Null for outputs replayed from the response cache, which stores only the numeric result.</summary>
    public AdvisorVerdict? Verdict { get; init; }

    public required double Confidence { get; init; }

    public required int Severity { get; init; }

    /// <summary>Names of the observed-data blocks (<c>evidence_N</c>, <c>event_N</c>) the model cites.</summary>
    public IReadOnlyList<string> EvidenceIds { get; init; } = [];

    public required string Reason { get; init; }

    public IReadOnlyList<string> Reasons => string.IsNullOrWhiteSpace(Reason) ? [] : [Reason];
}

/// <summary>Result of validating raw model output; failure carries reasons, never partial data.</summary>
public sealed record ValidationOutcome
{
    public required bool Succeeded { get; init; }

    public ValidatedClassificationOutput? Output { get; init; }

    public IReadOnlyList<string> Errors { get; init; } = [];

    public static ValidationOutcome Success(ValidatedClassificationOutput output) =>
        new() { Succeeded = true, Output = output };

    public static ValidationOutcome Failure(params string[] errors) =>
        new() { Succeeded = false, Errors = errors };
}

/// <summary>
/// Strict validator for AI classification output (Section 4/9 requirements:
/// free-form model output must never trigger actions; only schema-validated
/// output reaches the policy engine).  Deliberately hand-rolled on
/// System.Text.Json: no third-party schema dependency, fail-closed on
/// anything unexpected.
///
/// Accepted shape (all other top-level properties are rejected):
/// {
///   "verdict": "raise" | "hold" | "lower" (required),
///   "severity": integer in [0,10] (required),
///   "confidence": number in [0,1] (required),
///   "evidence_ids": array of strings (required, may be empty),
///   "reason": non-empty string (required; longer values are truncated)
/// }
/// </summary>
public sealed class ClassificationOutputValidator
{
    /// <summary>Upper bound on raw model output; oversized responses are rejected outright.</summary>
    public const int MaxOutputLength = 65_536;

    public const int MaxReasonLength = 500;

    public const int MaxEvidenceIds = 32;

    private const int MaxEvidenceIdLength = 64;

    private static readonly string[] KnownProperties =
    [
        "verdict", "severity", "confidence", "evidence_ids", "reason",
    ];

    public ValidationOutcome Validate(string? rawOutput)
    {
        if (string.IsNullOrWhiteSpace(rawOutput))
        {
            return ValidationOutcome.Failure("Model output is empty.");
        }

        if (rawOutput.Length > MaxOutputLength)
        {
            return ValidationOutcome.Failure($"Model output exceeds {MaxOutputLength} characters.");
        }

        var json = StripCodeFence(rawOutput.Trim());

        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 8 });
        }
        catch (JsonException ex)
        {
            return ValidationOutcome.Failure($"Model output is not valid JSON: {ex.Message}");
        }

        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return ValidationOutcome.Failure("Model output is not a JSON object.");
            }

            var errors = new List<string>();

            foreach (var property in root.EnumerateObject())
            {
                if (!KnownProperties.Contains(property.Name, StringComparer.Ordinal))
                {
                    errors.Add($"Unexpected property '{property.Name}'.");
                }
            }

            var verdict = RequireVerdict(root, errors);
            var confidence = RequireNumber(root, "confidence", 0.0, 1.0, errors);
            var severity = RequireInteger(root, "severity", 0, 10, errors);
            var evidenceIds = RequireStringArray(root, "evidence_ids", errors);
            var reason = RequireString(root, "reason", errors);
            if (evidenceIds is not null && evidenceIds.Count > MaxEvidenceIds)
            {
                errors.Add($"Property 'evidence_ids' must contain at most {MaxEvidenceIds} entries.");
            }

            if (evidenceIds is not null && evidenceIds.Any(id => id.Length > MaxEvidenceIdLength))
            {
                errors.Add($"Property 'evidence_ids' entries must be at most {MaxEvidenceIdLength} characters.");
            }

            if (errors.Count > 0)
            {
                return ValidationOutcome.Failure([.. errors]);
            }

            var trimmedReason = reason!.Trim();
            return ValidationOutcome.Success(new ValidatedClassificationOutput
            {
                Verdict = verdict!.Value,
                Confidence = confidence!.Value,
                Severity = severity!.Value,
                EvidenceIds = evidenceIds!.Distinct(StringComparer.Ordinal).ToList(),
                Reason = trimmedReason.Length <= MaxReasonLength ? trimmedReason : trimmedReason[..MaxReasonLength],
            });
        }
    }

    private static string StripCodeFence(string text)
    {
        // Models frequently wrap JSON in Markdown fences; accept that one
        // cosmetic variation and nothing else.
        if (text.StartsWith("```", StringComparison.Ordinal))
        {
            var firstNewline = text.IndexOf('\n', StringComparison.Ordinal);
            var lastFence = text.LastIndexOf("```", StringComparison.Ordinal);
            if (firstNewline >= 0 && lastFence > firstNewline)
            {
                return text[(firstNewline + 1)..lastFence].Trim();
            }
        }

        return text;
    }

    private static string? RequireString(JsonElement root, string name, List<string> errors)
    {
        if (!root.TryGetProperty(name, out var element))
        {
            errors.Add($"Missing required property '{name}'.");
            return null;
        }

        if (element.ValueKind != JsonValueKind.String || string.IsNullOrWhiteSpace(element.GetString()))
        {
            errors.Add($"Property '{name}' must be a non-empty string.");
            return null;
        }

        return element.GetString();
    }

    private static AdvisorVerdict? RequireVerdict(JsonElement root, List<string> errors)
    {
        var text = RequireString(root, "verdict", errors);
        if (text is null)
        {
            return null;
        }

        switch (text)
        {
            case "raise": return AdvisorVerdict.Raise;
            case "hold": return AdvisorVerdict.Hold;
            case "lower": return AdvisorVerdict.Lower;
            default:
                errors.Add("Property 'verdict' must be one of: raise, hold, lower.");
                return null;
        }
    }

    private static double? RequireNumber(JsonElement root, string name, double min, double max, List<string> errors)
    {
        if (!root.TryGetProperty(name, out var element))
        {
            errors.Add($"Missing required property '{name}'.");
            return null;
        }

        if (element.ValueKind != JsonValueKind.Number || !element.TryGetDouble(out var value) || double.IsNaN(value))
        {
            errors.Add($"Property '{name}' must be a number.");
            return null;
        }

        if (value < min || value > max)
        {
            errors.Add($"Property '{name}' must be within [{min}, {max}].");
            return null;
        }

        return value;
    }

    private static int? RequireInteger(JsonElement root, string name, int min, int max, List<string> errors)
    {
        if (!root.TryGetProperty(name, out var element))
        {
            errors.Add($"Missing required property '{name}'.");
            return null;
        }

        if (element.ValueKind != JsonValueKind.Number || !element.TryGetInt32(out var value))
        {
            errors.Add($"Property '{name}' must be an integer.");
            return null;
        }

        if (value < min || value > max)
        {
            errors.Add($"Property '{name}' must be within [{min}, {max}].");
            return null;
        }

        return value;
    }

    private static IReadOnlyList<string>? RequireStringArray(JsonElement root, string name, List<string> errors)
    {
        if (!root.TryGetProperty(name, out var element))
        {
            errors.Add($"Missing required property '{name}'.");
            return null;
        }

        if (element.ValueKind != JsonValueKind.Array)
        {
            errors.Add($"Property '{name}' must be an array of strings.");
            return null;
        }

        var values = new List<string>();
        foreach (var item in element.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String || string.IsNullOrWhiteSpace(item.GetString()))
            {
                errors.Add($"Property '{name}' must contain only non-empty strings.");
                return null;
            }

            values.Add(item.GetString()!);
        }

        return values;
    }
}
