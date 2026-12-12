using System.Buffers.Binary;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace WinBridge.Guest;

// Win32 requires DELETE access for rename and discard by handle. FileShare.None
// prevents another opener from editing, renaming or replacing the staging file.
internal sealed class StagingFile : IDisposable
{
    private const uint ReadWriteDelete = 0xC0010000;
    private const uint CreateNew = 1;
    private const uint FileAttributeNormal = 0x80;
    private const int FileRenameInfo = 3;
    private const int FileDispositionInfo = 4;
    public SafeFileHandle Handle { get; }

    public StagingFile(string path)
    {
#if !WINDOWS
        if (!OperatingSystem.IsWindows())
        {
            Handle = File.OpenHandle(path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
            testPath = path;
            return;
        }
#endif
        Handle = CreateFileW(path, ReadWriteDelete, 0, 0, CreateNew, FileAttributeNormal, 0);
        if (Handle.IsInvalid)
            throw Win32Failure();
        try { DeleteOnClose(true); }
        catch { Handle.Dispose(); throw; }
    }

    public void Publish(string destination)
    {
#if !WINDOWS
        if (testPath != null)
        {
            if (!OriginalFile(testPath))
                throw new IOException("Staging file was moved.");
            File.Move(testPath, destination, overwrite: true);
            testPath = null;
            return;
        }
#endif
        // FILE_RENAME_INFO contains replace flags, one aligned null HANDLE,
        // a 32-bit byte length, and the inline UTF-16 name. No close/reopen gap.
        int lengthOffset = 2 * IntPtr.Size;
        int nameOffset = lengthOffset + sizeof(uint);
        int length = Encoding.Unicode.GetByteCount(destination);
        var info = new byte[nameOffset + length + sizeof(char)];
        info[0] = 1; // ReplaceIfExists
        BinaryPrimitives.WriteInt32LittleEndian(info.AsSpan(lengthOffset), length);
        Encoding.Unicode.GetBytes(destination, info.AsSpan(nameOffset));
        DeleteOnClose(false);
        if (!SetFileInformationByHandle(Handle, FileRenameInfo, info, info.Length))
        {
            var error = Win32Failure();
            DeleteOnClose(true);
            throw error;
        }
    }

    public void Dispose()
    {
#if !WINDOWS
        if (testPath != null && !Handle.IsClosed)
        {
            try { if (OriginalFile(testPath)) File.Delete(testPath); }
            finally { Handle.Dispose(); }
            return;
        }
#endif
        Handle.Dispose();
    }

    private void DeleteOnClose(bool delete)
    {
        if (!SetFileInformationByHandle(Handle, FileDispositionInfo, [delete ? (byte)1 : (byte)0], 1))
            throw Win32Failure();
    }

    private static IOException Win32Failure()
    {
        var error = new Win32Exception(Marshal.GetLastWin32Error());
        return new IOException(error.Message, error);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileInformationByHandle(
        SafeFileHandle file, int kind, byte[] information, int length);

#if !WINDOWS
    // Only for host-side protocol tests on Unix. Not part of the Windows agent.
    private string? testPath;

    // Check device and inode in the leading fields of 64-bit Darwin stat.
    [StructLayout(LayoutKind.Explicit, Size = 256)]
    private struct Identity
    {
        [FieldOffset(0)] public uint Device;
        [FieldOffset(8)] public ulong Inode;
    }

    private bool OriginalFile(string path) =>
        fstat(Handle, out var held) == 0 && lstat(path, out var named) == 0 &&
        held.Device == named.Device && held.Inode == named.Inode;

    [DllImport("libc")]
    private static extern int fstat(SafeFileHandle file, out Identity identity);

    [DllImport("libc")]
    private static extern int lstat(string path, out Identity identity);
#endif
}
