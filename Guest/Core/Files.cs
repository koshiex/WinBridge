using System.IO;

namespace WinBridge.Guest;

internal static class Files
{
    private const int Chunk = 1 << 20;

    public static object Read(Arguments args)
    {
        var path = LocalPath(args.Required("path"));
        int count = (int)args.Number("count", 1, Chunk);
        long offset = args.Number("offset", 0, long.MaxValue);
        using var file = File.OpenRead(path);
        if (offset > file.Length)
            throw new GuestError("offset_mismatch", "Read starts past the end of the file.");

        file.Position = offset;
        byte[] data = new byte[Math.Min(file.Length - offset, count)];
        file.ReadExactly(data);
        return new { data, eof = file.Position >= file.Length };
    }

    public static object Write(Arguments args)
    {
        var path = LocalPath(args.Required("path"));
        long offset = args.Number("offset", 0, long.MaxValue);
        var bytes = ChunkData(args);

        using var file = File.Open(path, offset == 0 ? FileMode.Create : FileMode.Open, FileAccess.Write, FileShare.None);
        if (offset != file.Length)
            throw new GuestError("offset_mismatch", "Write offset must equal the existing file size.");

        file.Position = offset;
        file.Write(bytes);
        return new { written = bytes.Length, size = file.Position };
    }

    internal static byte[] ChunkData(Arguments args)
    {
        string encoded = args.Required("data", allowEmpty: true);
        byte[] bytes;
        try { bytes = Convert.FromBase64String(encoded); }
        catch (FormatException) { throw GuestError.Invalid("Invalid base64 data."); }
        if (bytes.Length > Chunk)
            throw GuestError.Invalid("Chunk is larger than 1 MiB.");
        return bytes;
    }

    internal static string LocalPath(string path)
    {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith("//", StringComparison.Ordinal) ||
            (OperatingSystem.IsWindows() && (path.Length < 3 || !char.IsAsciiLetter(path[0]) || path[1] != ':')))
            throw GuestError.Invalid("Provide an absolute path on a local guest drive.");
        return path;
    }
}
