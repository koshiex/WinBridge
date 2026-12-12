using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace WinBridge.Guest;

internal sealed class GuestError(string code, string message) : Exception(message)
{
    public string Code { get; } = code;

    public static GuestError Invalid(string message) => new("invalid_arguments", message);
}

internal static class SessionPolicy
{
    public static bool Allowed(bool interactive, int session, bool elevated) =>
        interactive && session > 0 && !elevated;
}

internal sealed class Endpoint(IDesktop desktop)
{
    internal const int MaxRequest = 4 << 20;
    private const int MaxResponse = 64 << 20;

    // Requests are serial. Never resume a staging file across a detected disconnect.
    private Upload? upload;

    public void Serve(Stream input, Stream output)
    {
        try { ReadFrames(input, output); }
        finally { CancelUpload(); }
    }

    // Frame the byte stream before parsing. UTF-8 characters may span several reads.
    private void ReadFrames(Stream input, Stream output)
    {
        byte[] buffer = new byte[16 * 1024];
        using var frame = new MemoryStream();
        bool oversized = false;

        for (int read; (read = input.Read(buffer, 0, buffer.Length)) != 0;)
        {
            var bytes = buffer.AsSpan(0, read);
            while (!bytes.IsEmpty)
            {
                int newline = bytes.IndexOf((byte)'\n');
                int size = newline < 0 ? bytes.Length : newline;
                oversized |= frame.Length + size > MaxRequest;
                if (!oversized)
                    frame.Write(bytes[..size]);
                if (newline < 0)
                    break;

                byte[] response = oversized
                    ? Failure(null, "request_too_large", "Requests are limited to 4 MiB.")
                    : Reply(frame.GetBuffer().AsMemory(0, (int)frame.Length));

                // Keep individual writes small enough for the virtual serial driver.
                for (int start = 0; start < response.Length; start += buffer.Length)
                    output.Write(response, start, Math.Min(buffer.Length, response.Length - start));
                output.WriteByte((byte)'\n');
                output.Flush();

                frame.SetLength(0);
                oversized = false;
                bytes = bytes[(newline + 1)..];
            }
        }
    }

    public byte[] Reply(ReadOnlyMemory<byte> frame)
    {
        string? id = null;
        try
        {
            if (frame.Length > MaxRequest)
                throw new GuestError("request_too_large", "Requests are limited to 4 MiB.");
            using var document = JsonDocument.Parse(frame, new JsonDocumentOptions
            {
                MaxDepth = 16,
                AllowDuplicateProperties = false
            });
            var request = document.RootElement;
            if (request.ValueKind != JsonValueKind.Object ||
                !request.TryGetProperty("id", out var idField) ||
                idField.ValueKind != JsonValueKind.String ||
                idField.GetString() is not { Length: > 0 and <= 128 } validId)
                throw new GuestError("invalid_request", "Expected a nonempty string id of up to 128 characters.");
            id = validId;
            if (!request.TryGetProperty("op", out var op) || op.ValueKind != JsonValueKind.String ||
                !request.TryGetProperty("args", out var args) || args.ValueKind != JsonValueKind.Object)
                throw new GuestError("invalid_request", "Expected string op and object args.");

            object result = Dispatch(op.GetString()!, new Arguments(args));
            byte[] response = JsonSerializer.SerializeToUtf8Bytes(new { id, ok = true, result });
            if (response.Length > MaxResponse)
                throw new GuestError("response_too_large", "Response exceeds 64 MiB.");
            return response;
        }
        catch (JsonException) { return Failure(id, "bad_json", "Invalid JSON request."); }
        catch (GuestError error) { return Failure(id, error.Code, error.Message); }
        catch (UnauthorizedAccessException) { return Failure(id, "access_denied", "Access denied in this session."); }
        catch (FileNotFoundException) { return Failure(id, "not_found", "File not found."); }
        catch (DirectoryNotFoundException) { return Failure(id, "not_found", "Directory not found."); }
        catch (IOException e) { return Failure(id, "io_error", e.Message); }
        catch (ArgumentException e) { return Failure(id, "invalid_arguments", e.Message); }
        catch (Exception e) { return Failure(id, "operation_failed", e.Message); }
    }

    private static byte[] Failure(string? id, string code, string message) =>
        JsonSerializer.SerializeToUtf8Bytes(new { id, ok = false, error = new { code, message } });

    private void CancelUpload()
    {
        var abandoned = upload;
        upload = null;
        abandoned?.Dispose();
    }

    private object Begin(Arguments args)
    {
        string path = Files.LocalPath(args.Required("path"));
        long size = args.Number("size", 0, long.MaxValue);
        // Vioserial does not guarantee we observe every host reconnect.
        CancelUpload();
        upload = new Upload(path, size);
        return new { uploadId = upload.Id };
    }

    private Upload Current(Arguments args)
    {
        if (args.Required("uploadId") != upload?.Id || upload == null)
            throw new GuestError("unknown_upload", "No active upload with that ID.");
        return upload;
    }

    private object Finish(Arguments args, bool commit)
    {
        using var file = Current(args);
        upload = null;
        return commit ? file.Commit() : new { aborted = true };
    }

    private object Dispatch(string op, Arguments args) => op switch
    {
        "ping" => new
        {
            version = 1,
            session = Process.GetCurrentProcess().SessionId,
            architecture = RuntimeInformation.ProcessArchitecture.ToString(),
            interactive = Environment.UserInteractive
        },
        "run" => Commands.Run(args),
        "powershell" => Commands.PowerShell(args),
        "file.read" => Files.Read(args),
        "file.write" => Files.Write(args),
        "file.begin" => Begin(args),
        "file.append" => Current(args).Append(args),
        "file.commit" => Finish(args, commit: true),
        "file.abort" => Finish(args, commit: false),
        _ => desktop.Perform(DesktopAction.Parse(op, args))
    };
}
