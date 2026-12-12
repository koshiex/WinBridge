using System.Text.Json;

namespace WinBridge.Guest;

internal readonly struct Arguments(JsonElement fields)
{
    public string? Optional(string name, bool allowEmpty = false)
    {
        if (!fields.TryGetProperty(name, out var field))
            return null;
        if (field.ValueKind != JsonValueKind.String)
            throw GuestError.Invalid($"{name} must be a string.");
        string value = field.GetString()!;
        if (value.Contains('\0') || (!allowEmpty && string.IsNullOrWhiteSpace(value)))
            throw GuestError.Invalid($"{name} is empty or contains a null character.");
        return value;
    }

    public string Required(string name, bool allowEmpty = false) =>
        Optional(name, allowEmpty) ?? throw GuestError.Invalid($"Missing {name}.");

    public long Number(string name, long minimum, long maximum, long? fallback = null)
    {
        if (!fields.TryGetProperty(name, out var field) && fallback.HasValue)
            return fallback.Value;
        if (field.ValueKind != JsonValueKind.Number || !field.TryGetInt64(out long value) ||
            value < minimum || value > maximum)
            throw GuestError.Invalid($"{name} must be an integer between {minimum} and {maximum}.");
        return value;
    }

    public string[] Strings(string name)
    {
        if (!fields.TryGetProperty(name, out var field))
            return [];
        if (field.ValueKind != JsonValueKind.Array)
            throw GuestError.Invalid($"{name} must be an array of strings.");
        var result = new List<string>();
        foreach (var element in field.EnumerateArray())
        {
            if (element.ValueKind != JsonValueKind.String || element.GetString()!.Contains('\0'))
                throw GuestError.Invalid($"{name} must contain strings without null characters.");
            result.Add(element.GetString()!);
        }
        return [.. result];
    }
}

internal interface IDesktop
{
    object Perform(DesktopAction action);
}

internal abstract record DesktopAction
{
    public sealed record Screenshot : DesktopAction;
    public sealed record Click(int X, int Y) : DesktopAction;
    public sealed record TypeText(string Text) : DesktopAction;
    public sealed record Tree(int Depth, int Limit) : DesktopAction;
    public sealed record Select(string Op, string? Name, string? AutomationId, string? Value, int TimeoutMs) : DesktopAction;

    public static DesktopAction Parse(string op, Arguments args)
    {
        switch (op)
        {
            case "screenshot": return new Screenshot();
            case "click":
                return new Click((int)args.Number("x", 0, int.MaxValue), (int)args.Number("y", 0, int.MaxValue));
            case "type":
                var text = args.Required("text", allowEmpty: true);
                if (text.Length > 65_536)
                    throw GuestError.Invalid("Text is limited to 65536 UTF-16 code units.");
                return new TypeText(text);
            case "ui.tree":
                return new Tree((int)args.Number("depth", 0, 32, 6), (int)args.Number("limit", 1, 4096, 256));
            case "ui.invoke":
            case "ui.set":
            case "ui.wait":
                var name = args.Optional("name");
                var automationId = args.Optional("automationId");
                if (name == null && automationId == null)
                    throw GuestError.Invalid("Specify name or automationId.");
                string? value = op == "ui.set" ? args.Required("value", allowEmpty: true) : null;
                int timeoutMs = (int)args.Number("timeoutMs", 1, 600_000, op == "ui.wait" ? 10_000 : 5_000);
                return new Select(op, name, automationId, value, timeoutMs);
            default: throw new GuestError("unknown_operation", "Operation is not supported.");
        }
    }
}
