using System.IO;

namespace WinBridge.Guest;

internal sealed class Upload : IDisposable
{
    public string Id { get; } = Guid.NewGuid().ToString("N");
    private readonly string destination;
    private readonly long expected;
    private readonly StagingFile file;
    private long received;

    public Upload(string path, long size)
    {
        destination = Path.GetFullPath(path);
        if (string.IsNullOrEmpty(Path.GetFileName(destination)) || Directory.Exists(destination) ||
            (OperatingSystem.IsWindows() && destination.AsSpan(2).Contains(':')))
            throw GuestError.Invalid("Provide a destination file, without a directory or alternate data stream.");
        expected = size;
        string directory = Path.GetDirectoryName(destination)!;
        file = new StagingFile(Path.Combine(directory, $".winbridge-{Guid.NewGuid():N}.tmp"));
    }

    public object Append(Arguments args)
    {
        long offset = args.Number("offset", 0, long.MaxValue);
        if (offset != received)
            throw new GuestError("offset_mismatch", "Append at the current upload size.");
        var chunk = Files.ChunkData(args);
        if (chunk.Length == 0)
            throw GuestError.Invalid("Upload chunks must contain data.");
        if (chunk.Length > expected - received)
            throw new GuestError("size_mismatch", "Chunk exceeds declared upload size.");
        RandomAccess.Write(file.Handle, chunk, received);
        received += chunk.Length;
        return new { written = chunk.Length, size = received };
    }

    public object Commit()
    {
        if (received != expected || RandomAccess.GetLength(file.Handle) != expected)
            throw new GuestError("size_mismatch", "Upload is incomplete.");
        RandomAccess.FlushToDisk(file.Handle);
        file.Publish(destination);
        return new { size = received };
    }

    public void Dispose() => file.Dispose();
}
