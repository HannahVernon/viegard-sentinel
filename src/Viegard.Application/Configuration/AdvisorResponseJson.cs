using System.Text.Json;

namespace Viegard.Application.Configuration;

/// <summary>Builds the JSON document stored with a consult from raw model output (a PostgreSQL <c>jsonb</c> value).</summary>
public static class AdvisorResponseJson
{
    public const int MaxLength = 16_384;

    /// <summary>Returns the model's JSON unchanged when it parses, otherwise the text as a JSON string.  Null for empty output.</summary>
    public static string? FromRaw(string? rawOutput)
    {
        if (string.IsNullOrWhiteSpace(rawOutput))
        {
            return null;
        }

        var trimmed = rawOutput.Trim();
        if (trimmed.Length > MaxLength)
        {
            return JsonSerializer.Serialize(new { truncated = true, length = trimmed.Length });
        }

        try
        {
            using var document = JsonDocument.Parse(trimmed, new JsonDocumentOptions { MaxDepth = 16 });
            return document.RootElement.GetRawText();
        }
        catch (JsonException)
        {
            return JsonSerializer.Serialize(trimmed);
        }
    }

    /// <summary>One entry per ensemble model, each holding that model's raw output as JSON.</summary>
    public static string? FromAttempts(IEnumerable<(string ModelId, string? RawOutput)> attempts)
    {
        var entries = attempts
            .Select(a => (a.ModelId, Json: FromRaw(a.RawOutput)))
            .Where(a => a.Json is not null)
            .ToList();
        if (entries.Count == 0)
        {
            return null;
        }

        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartArray();
            foreach (var entry in entries)
            {
                writer.WriteStartObject();
                writer.WriteString("modelId", entry.ModelId);
                writer.WritePropertyName("output");
                using var output = JsonDocument.Parse(entry.Json!);
                output.RootElement.WriteTo(writer);
                writer.WriteEndObject();
            }

            writer.WriteEndArray();
        }

        return System.Text.Encoding.UTF8.GetString(stream.ToArray());
    }
}
