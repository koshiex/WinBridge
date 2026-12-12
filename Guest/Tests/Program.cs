using System.Text;
using System.Text.Json;
using WinBridge.Guest;

if (args is ["--record-argument", var destination, var argument])
{
    File.WriteAllText(destination, argument);
    return;
}

if (args is ["--check-directory", var resultFile, var marker])
{
    File.WriteAllText(resultFile, File.Exists(marker) ? "1" : "0");
    return;
}

var assertions = 0;
void Check(bool condition, string description)
{
    if (!condition)
        throw new Exception(description);
    assertions++;
}

var desktop = new FakeDesktop();
var endpoint = new Endpoint(desktop);

JsonElement Parse(byte[] data) => JsonSerializer.Deserialize<JsonElement>(data);

JsonElement Request(string op, object args)
{
    var request = JsonSerializer.SerializeToUtf8Bytes(new { id = "test-1", op, args });
    var reply = Parse(endpoint.Reply(request));
    Check(reply.GetProperty("id").GetString() == "test-1", $"{op} reply ID");
    return reply;
}

void Error(JsonElement reply, string code)
{
    Check(!reply.GetProperty("ok").GetBoolean(), $"{code} should not succeed");
    Check(reply.GetProperty("error").GetProperty("code").GetString() == code, $"{code} expected, got {reply}");
}

JsonElement Result(JsonElement reply)
{
    Check(reply.GetProperty("ok").GetBoolean(), $"unexpected error {reply}");
    return reply.GetProperty("result");
}

Error(Parse(endpoint.Reply("{"u8.ToArray())), "bad_json");
Error(Parse(endpoint.Reply("[]"u8.ToArray())), "invalid_request");
Error(Parse(endpoint.Reply("""{"id":"1","op":"ping","op":"run","args":{}}"""u8.ToArray())), "bad_json");
Error(Parse(endpoint.Reply("""{"id":"","op":"ping","args":{}}"""u8.ToArray())), "invalid_request");
Error(Parse(endpoint.Reply("""{"id":"1","args":{}}"""u8.ToArray())), "invalid_request");
Error(Parse(endpoint.Reply("{\"id\":true}"u8.ToArray())), "invalid_request");
Error(Parse(endpoint.Reply("{\"id\":\"1\",\"op\":\"ping\",\"args\":[]}"u8.ToArray())), "invalid_request");
Error(Parse(endpoint.Reply(new byte[Endpoint.MaxRequest + 1])), "request_too_large");
Error(Request("other", new { }), "unknown_operation");
Error(Request("run", new { path = Environment.ProcessPath, arguments = "file.txt" }), "invalid_arguments");
foreach (var invalid in new[] { "missing-test-program.exe", @"C:missing.exe", @"\missing.exe",
    @"\\host\share\missing.exe", @"\\?\C:\missing.exe", "//host/share/missing.exe" })
    Error(Request("run", new { path = invalid }), "invalid_arguments");
Error(Request("powershell", new { script = "whoami", timeoutMs = -1 }), "invalid_arguments");
Error(Request("ui.invoke", new { }), "invalid_arguments");
Error(Request("ui.set", new { automationId = "control" }), "invalid_arguments");
Error(Request("ui.wait", new { name = " " }), "invalid_arguments");
Error(Request("ui.tree", new { depth = -1 }), "invalid_arguments");
Error(Request("click", new { x = 42.5, y = 1 }), "invalid_arguments");
Check(desktop.Calls == 0, "invalid commands must not cause desktop actions");
Result(Request("ui.invoke", new { name = "Открыть" }));
Result(Request("ui.set", new { automationId = "search", value = "" }));
Result(Request("ui.wait", new { automationId = "toolbar", name = "Начало", timeoutMs = 500 }));
Result(Request("ui.tree", new { depth = 3, limit = 30 }));
Result(Request("click", new { x = 0, y = 0 }));
Result(Request("type", new { text = "Кириллица\nи 🐱" }));
Check(desktop.Calls == 6, "valid commands reach desktop once");

Check(!SessionPolicy.Allowed(interactive: false, session: 1, elevated: false), "noninteractive");
Check(!SessionPolicy.Allowed(interactive: true, session: 0, elevated: false), "services");
Check(!SessionPolicy.Allowed(interactive: true, session: 1, elevated: true), "admin");
Check(SessionPolicy.Allowed(interactive: true, session: 1, elevated: false), "ordinary session");

var folder = Directory.CreateTempSubdirectory("wb-tests-");
try
{
    var path = Path.Combine(folder.FullName, "Проверка с пробелами.bin");
    var log = Path.Combine(folder.FullName, "Тест аргументов.txt");
    const string expected = "Quoted \"текст\" and $literal; *";
    string executable = Environment.ProcessPath!;
    string[] ChildArgs(params string[] values) => Path.GetFileNameWithoutExtension(executable) == "dotnet"
        ? [typeof(FakeDesktop).Assembly.Location, .. values] : values;
    var started = Result(Request("run", new {
        path = executable, arguments = ChildArgs("--record-argument", log, expected)
    }));
    Check(started.GetProperty("pid").GetInt32() > 0, "process ID");
    Check(SpinWait.SpinUntil(() => File.Exists(log) && new FileInfo(log).Length == Encoding.UTF8.GetByteCount(expected),
        10_000), "process produced output");
    Check(File.ReadAllText(log) == expected, "arguments survive process launch without shell interpretation");

    var working = folder.CreateSubdirectory("Рабочая папка");
    string markerFile = $"marker-{Guid.NewGuid():N}";
    File.WriteAllText(Path.Combine(working.FullName, markerFile), "");
    string resultFilePath = Path.Combine(folder.FullName, "cwd.txt");
    string originalDirectory = Environment.CurrentDirectory;
    Result(Request("run", new {
        path = executable, arguments = ChildArgs("--check-directory", resultFilePath, markerFile),
        workingDirectory = working.FullName
    }));
    Check(SpinWait.SpinUntil(() => File.Exists(resultFilePath) && new FileInfo(resultFilePath).Length > 0, 10_000),
        "working-directory probe finished");
    Check(File.ReadAllText(resultFilePath) == "1", "workingDirectory applies to the child process");
    Check(Environment.CurrentDirectory == originalDirectory, "child launch does not change the agent's directory");
    foreach (var invalid in new object?[] {
        null, 12, "", " ", "dir\0name", ".", "..", "relative/path", @"C:dir", @"\\share\dir",
        @"\\?\C:\Windows", log, Path.Combine(folder.FullName, "missing")
    })
        Error(Request("run", new { path = Path.Combine(folder.FullName, "missing-test-program"), workingDirectory = invalid }), "invalid_arguments");

    var bytes = new byte[1 << 20];
    new Random(42).NextBytes(bytes);
    Result(Request("file.write", new { path, data = Convert.ToBase64String(bytes), offset = 0 }));
    Result(Request("file.write", new { path, data = "YWI=", offset = bytes.Length }));
    var part = Result(Request("file.read", new { path, count = bytes.Length, offset = 0 }));
    Check(!part.GetProperty("eof").GetBoolean(), "at least two bytes left");
    Check(part.GetProperty("data").GetBytesFromBase64().SequenceEqual(bytes), "binary round-trip");
    var last = Result(Request("file.read", new { path, count = 1024, offset = bytes.Length }));
    Check(last.GetProperty("eof").GetBoolean(), "end of file");
    Check(last.GetProperty("data").GetString() == "YWI=", "last two bytes");
    Error(Request("file.write", new { path, offset = 0, data = "not base64!" }), "invalid_arguments");
    Check(new FileInfo(path).Length == bytes.Length + 2, "invalid data leaves original file intact");
    Error(Request("file.write", new { path, offset = 1, data = "Yw==" }), "offset_mismatch");
    Error(Request("file.read", new { path, count = 0, offset = 0 }), "invalid_arguments");
    Error(Request("file.read", new { path, count = bytes.Length + 1, offset = 0 }), "invalid_arguments");
    Error(Request("file.read", new { path, count = 1, offset = -1 }), "invalid_arguments");
    Result(Request("file.write", new { path, offset = 0, data = "" }));
    Check(new FileInfo(path).Length == 0, "first chunk truncates a previous file");

    string Begin(long size, string? destination = null)
    {
        var value = Result(Request("file.begin", new { path = destination ?? path, size }));
        string id = value.GetProperty("uploadId").GetString()!;
        Check(Guid.TryParseExact(id, "N", out _), "opaque upload handle");
        return id;
    }

    JsonElement Append(string uploadId, long offset, string data) =>
        Request("file.append", new { uploadId, offset, data });
    string[] Staged() => Directory.GetFiles(folder.FullName, ".winbridge-*.tmp");
    File.WriteAllText(path, "old");
    var uploadId = Begin(bytes.Length + 2);
    Check(Staged().Length == 1, "one exclusive staging file");
    Error(Request("file.begin", new { path = "relative", size = 1 }), "invalid_arguments");
    Error(Request("file.begin", new { path, size = -1 }), "invalid_arguments");
    Error(Request("file.abort", new { path }), "invalid_arguments");
    Error(Request("file.abort", new { uploadId = path }), "unknown_upload");
    Error(Request("file.commit", new { uploadId = path }), "unknown_upload");
    Error(Append("other", 0, "YWI="), "unknown_upload");
    Error(Append(uploadId, 1, "YWI="), "offset_mismatch");
    Error(Append(uploadId, 0, "not base64!"), "invalid_arguments");
    Error(Append(uploadId, 0, ""), "invalid_arguments");
    Error(Append(uploadId, 0, Convert.ToBase64String(new byte[bytes.Length + 1])), "invalid_arguments");
    var firstBlock = Result(Append(uploadId, 0, Convert.ToBase64String(bytes)));
    Check(firstBlock.GetProperty("written").GetInt32() == bytes.Length &&
        firstBlock.GetProperty("size").GetInt32() == bytes.Length, "first block byte count");
    Error(Append(uploadId, bytes.Length, "YWJj"), "size_mismatch");
    var secondBlock = Result(Append(uploadId, bytes.Length, "YWI="));
    Check(secondBlock.GetProperty("written").GetInt32() == 2 &&
        secondBlock.GetProperty("size").GetInt32() == bytes.Length + 2, "second block byte count");
    Check(File.ReadAllText(path) == "old", "destination unchanged even after final chunk");
    var committed = Result(Request("file.commit", new { uploadId, path = log }));
    Check(committed.GetProperty("size").GetInt32() == bytes.Length + 2, "correct committed length");
    Check(File.ReadAllBytes(path).SequenceEqual(bytes.Concat("ab"u8.ToArray())) &&
        File.ReadAllText(log) == expected && Staged().Length == 0, "commit targets begin path only");
    Error(Request("file.commit", new { uploadId }), "unknown_upload");

    File.WriteAllText(path, "original");
    uploadId = Begin(3);
    Result(Append(uploadId, 0, "YWI="));
    Error(Request("file.commit", new { uploadId }), "size_mismatch");
    Check(File.ReadAllText(path) == "original" && Staged().Length == 0, "short commit cancels upload");
    uploadId = Begin(2);
    Result(Append(uploadId, 0, "YWI="));
    var cancelled = Result(Request("file.abort", new { uploadId, path = log }));
    Check(cancelled.GetProperty("aborted").GetBoolean() && File.ReadAllText(log) == expected &&
        Staged().Length == 0 && File.ReadAllText(path) == "original", "abort only discards its own file");
    var oldId = Begin(1);
    uploadId = Begin(0);
    Error(Request("file.abort", new { uploadId = oldId }), "unknown_upload");
    Check(Staged().Length == 1, "next begin discards abandoned transfer");
    Result(Request("file.commit", new { uploadId }));
    Check(new FileInfo(path).Length == 0 && Staged().Length == 0, "empty upload replaces destination");

    var newPath = Path.Combine(folder.FullName, "new.txt");
    uploadId = Begin(2, newPath);
    Result(Append(uploadId, 0, "YWI="));
    Check(!File.Exists(newPath), "new file hidden until commit");
    Result(Request("file.commit", new { uploadId }));
    Check(File.ReadAllText(newPath) == "ab", "new file published");

    var begin = JsonSerializer.SerializeToUtf8Bytes(new { id = "test", op = "file.begin", args = new { path = newPath, size = 10 } });
    using var disconnect = new MemoryStream([.. begin, (byte)'\n']);
    using var replies = new MemoryStream();
    endpoint.Serve(disconnect, replies);
    var stale = Result(Parse(replies.ToArray())).GetProperty("uploadId").GetString();
    Error(Request("file.commit", new { uploadId = stale }), "unknown_upload");
    Check(Staged().Length == 0 && File.ReadAllText(newPath) == "ab", "EOF discards incomplete transfer");
    disconnect.Position = 0;
    try { endpoint.Serve(disconnect, new BrokenPipe()); throw new Exception("write should have failed"); }
    catch (IOException) { }
    Check(Staged().Length == 0 && File.ReadAllText(newPath) == "ab", "broken output closes staging file");

    uploadId = Begin(2, newPath);
    Result(Append(uploadId, 0, "Y2Q="));
    var stage = Staged().Single();
    if (OperatingSystem.IsWindows())
    {
        try { File.Move(stage, stage + ".moved"); throw new Exception("staging file could be renamed"); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Result(Request("file.abort", new { uploadId }));
        Check(Staged().Length == 0 && File.ReadAllText(newPath) == "ab", "exclusive Windows handle");

        using (File.Open(newPath, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            uploadId = Begin(2, newPath);
            Result(Append(uploadId, 0, "Y2Q="));
            Error(Request("file.commit", new { uploadId }), "io_error");
        }
        Check(Staged().Length == 0 && File.ReadAllText(newPath) == "ab", "busy destination survives failed commit");
    }
    else
    {
        File.Move(stage, stage + ".moved");
        File.WriteAllText(stage, "xx");
        Error(Request("file.commit", new { uploadId }), "io_error");
        Check(File.ReadAllText(stage) == "xx" && File.ReadAllText(newPath) == "ab", "never publish or delete a substitute");
    }
}
finally
{
    folder.Delete(true);
}

string ping = "{\"id\":\"2\",\"op\":\"ping\",\"args\":{}}\n";
var mixed = new string('x', Endpoint.MaxRequest + 5) + "\n{\n" + ping + ping.TrimEnd() + "\r\n" + ping.TrimEnd();
using var reader = new SmallReads(Encoding.UTF8.GetBytes(mixed));
using var writer = new MemoryStream();
endpoint.Serve(reader, writer);
string[] frames = Encoding.UTF8.GetString(writer.ToArray()).Split('\n', StringSplitOptions.RemoveEmptyEntries);
Check(frames.Length == 4, "discard a partial final frame, keep both valid pings");
Error(JsonSerializer.Deserialize<JsonElement>(frames[0]), "request_too_large");
Error(JsonSerializer.Deserialize<JsonElement>(frames[1]), "bad_json");
foreach (string frame in frames.Skip(2))
    Check(JsonSerializer.Deserialize<JsonElement>(frame).GetProperty("ok").GetBoolean(), "valid ping after bad frame");

Console.WriteLine($"OK: {assertions} assertions");

sealed class SmallReads(byte[] data) : MemoryStream(data)
{
    public override int Read(byte[] buffer, int offset, int count) => base.Read(buffer, offset, Math.Min(count, 31));
}

sealed class FakeDesktop : IDesktop
{
    public int Calls { get; private set; }

    public object Perform(DesktopAction action)
    {
        Calls++;
        return new { };
    }
}

sealed class BrokenPipe : MemoryStream
{
    public override void Write(byte[] buffer, int offset, int count) => throw new IOException("disconnected");
}
