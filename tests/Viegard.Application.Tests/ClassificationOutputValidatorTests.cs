using Viegard.Application.Inference.Validation;

namespace Viegard.Application.Tests;

public sealed class ClassificationOutputValidatorTests
{
    private readonly ClassificationOutputValidator _validator = new();

    private const string ValidJson = """
        {
          "verdict": "raise",
          "severity": 8,
          "confidence": 0.97,
          "evidence_ids": ["evidence_1", "event_2", "evidence_1"],
          "reason": "Known phishing pattern"
        }
        """;

    private static string Json(string verdict = "\"raise\"", string severity = "5", string confidence = "0.9", string evidence = "[\"evidence_1\"]", string reason = "\"ok\"") =>
        $$"""{ "verdict": {{verdict}}, "severity": {{severity}}, "confidence": {{confidence}}, "evidence_ids": {{evidence}}, "reason": {{reason}} }""";

    [Fact]
    public void Valid_output_is_accepted_and_evidence_ids_are_deduplicated()
    {
        var outcome = _validator.Validate(ValidJson);

        Assert.True(outcome.Succeeded);
        Assert.Equal(AdvisorVerdict.Raise, outcome.Output!.Verdict);
        Assert.Equal(0.97, outcome.Output.Confidence);
        Assert.Equal(8, outcome.Output.Severity);
        Assert.Equal(["evidence_1", "event_2"], outcome.Output.EvidenceIds);
        Assert.Equal("Known phishing pattern", outcome.Output.Reason);
    }

    [Fact]
    public void Code_fenced_json_is_accepted()
    {
        Assert.True(_validator.Validate($"```json\n{ValidJson}\n```").Succeeded);
    }

    [Fact]
    public void Long_reason_is_truncated()
    {
        var outcome = _validator.Validate(Json(reason: $"\"{new string('a', 900)}\""));

        Assert.True(outcome.Succeeded);
        Assert.Equal(ClassificationOutputValidator.MaxReasonLength, outcome.Output!.Reason.Length);
    }

    [Theory]
    [InlineData("\"ban\"")]
    [InlineData("\"Raise\"")]
    [InlineData("1")]
    public void Unknown_verdict_is_rejected(string verdict)
    {
        Assert.False(_validator.Validate(Json(verdict: verdict)).Succeeded);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    public void Empty_output_is_rejected(string? raw)
    {
        Assert.False(_validator.Validate(raw).Succeeded);
    }

    [Fact]
    public void Natural_language_output_is_rejected()
    {
        Assert.False(_validator.Validate("This email is definitely spam, you should delete it!").Succeeded);
    }

    [Fact]
    public void Truncated_json_is_rejected()
    {
        Assert.False(_validator.Validate("""{ "verdict": "raise", "confidence": 0.9, """).Succeeded);
    }

    [Theory]
    [InlineData("classification")]
    [InlineData("recommended_action")]
    [InlineData("execute_command")]
    public void Unknown_top_level_properties_are_rejected(string property)
    {
        var outcome = _validator.Validate(Json().TrimEnd('}') + $", \"{property}\": \"x\" }}");

        Assert.False(outcome.Succeeded);
        Assert.Contains(outcome.Errors, e => e.Contains(property, StringComparison.Ordinal));
    }

    [Theory]
    [InlineData("-0.1")]
    [InlineData("1.1")]
    [InlineData("\"high\"")]
    public void Invalid_confidence_is_rejected(string confidence)
    {
        Assert.False(_validator.Validate(Json(confidence: confidence)).Succeeded);
    }

    [Theory]
    [InlineData("-1")]
    [InlineData("11")]
    [InlineData("3.7")]
    [InlineData("\"severe\"")]
    public void Invalid_severity_is_rejected(string severity)
    {
        Assert.False(_validator.Validate(Json(severity: severity)).Succeeded);
    }

    [Fact]
    public void Missing_required_fields_are_all_reported()
    {
        var outcome = _validator.Validate("{}");

        Assert.False(outcome.Succeeded);
        foreach (var field in new[] { "verdict", "severity", "confidence", "evidence_ids", "reason" })
        {
            Assert.Contains(outcome.Errors, e => e.Contains(field, StringComparison.Ordinal));
        }
    }

    [Fact]
    public void Evidence_ids_with_non_string_entries_are_rejected()
    {
        Assert.False(_validator.Validate(Json(evidence: "[\"evidence_1\", 42]")).Succeeded);
    }

    [Fact]
    public void Too_many_evidence_ids_are_rejected()
    {
        var ids = string.Join(",", Enumerable.Range(1, ClassificationOutputValidator.MaxEvidenceIds + 1).Select(i => $"\"event_{i}\""));
        Assert.False(_validator.Validate(Json(evidence: $"[{ids}]")).Succeeded);
    }

    [Fact]
    public void Oversized_output_is_rejected()
    {
        var huge = "{ \"reason\": \"" + new string('a', ClassificationOutputValidator.MaxOutputLength) + "\" }";
        var outcome = _validator.Validate(huge);

        Assert.False(outcome.Succeeded);
        Assert.Contains(outcome.Errors, e => e.Contains("exceeds", StringComparison.Ordinal));
    }

    [Fact]
    public void Json_array_is_rejected()
    {
        Assert.False(_validator.Validate("[1, 2, 3]").Succeeded);
    }

    [Fact]
    public void Failure_never_carries_partial_output()
    {
        var outcome = _validator.Validate(Json(confidence: "2.0"));

        Assert.False(outcome.Succeeded);
        Assert.Null(outcome.Output);
    }
}
