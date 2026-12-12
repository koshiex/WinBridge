using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;

namespace WinBridge.Guest;

internal static class PortSetup
{
    public const string Name = "org.winbridge.agent";
    private const string HardwareId = @"{6FDE7547-1B65-48AE-B628-80BE62016026}\VIOSerialPort";
    private const uint DeviceHardwareId = 1;
    private const uint PhysicalObjectName = 14;
    private const uint SecuritySddl = 24;
    private const int ReadWrite = unchecked((int)0xc0000000);

    // Change a single device instance only. Require a matching global DOS link and VirtIO hardware ID.
    public static int Grant(SecurityIdentifier user)
    {
        for (int attempt = 0; attempt < 60; ++attempt)
        {
            try
            {
                if (TryGrant(user))
                    return 0;
            }
            catch (Exception e) when (e is Win32Exception or ArgumentException or InvalidOperationException)
            {
                return 12;
            }
            Thread.Sleep(1000);
        }
        return 11;
    }

    private static bool TryGrant(SecurityIdentifier user)
    {
        char[] name = new char[1024];
        if (QueryDosDeviceW(@"Global\" + Name, name, name.Length) == 0)
            return false;
        var target = new string(name, 0, Array.IndexOf(name, '\0'));

        const int presentAllClasses = 0x02 | 0x04;
        nint devices = SetupDiGetClassDevsW(0, null, 0, presentAllClasses);
        if (devices == -1)
            throw new Win32Exception(Marshal.GetLastWin32Error());
        try
        {
            var data = new DeviceInfo { Size = Marshal.SizeOf<DeviceInfo>() };
            for (uint i = 0; SetupDiEnumDeviceInfo(devices, i, ref data); i++)
            {
                if (!string.Equals(Get(devices, ref data, PhysicalObjectName), target, StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(Get(devices, ref data, DeviceHardwareId), HardwareId, StringComparison.OrdinalIgnoreCase))
                    continue;

                // Default from vioserial/sys/Port.c (SDDL_DEVOBJ_SYS_ALL_ADM_ALL).
                string existing = Get(devices, ref data, SecuritySddl) ?? "D:P(A;;GA;;;SY)(A;;GA;;;BA)";
                var descriptor = new CommonSecurityDescriptor(false, false, existing);
                descriptor.DiscretionaryAcl!.AddAccess(AccessControlType.Allow, user, ReadWrite,
                    InheritanceFlags.None, PropagationFlags.None);
                string sddl = descriptor.GetSddlForm(AccessControlSections.All);
                byte[] bytes = Encoding.Unicode.GetBytes(sddl + "\0");
                if (!SetupDiSetDeviceRegistryPropertyW(devices, ref data, SecuritySddl, bytes, bytes.Length))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                return true;
            }
            return false;
        }
        finally { SetupDiDestroyDeviceInfoList(devices); }
    }

    private static string? Get(nint devices, ref DeviceInfo data, uint property)
    {
        byte[] bytes = new byte[4096];
        if (!SetupDiGetDeviceRegistryPropertyW(devices, ref data, property, out _, bytes, bytes.Length, out int length))
        {
            int code = Marshal.GetLastWin32Error();
            if (property == PhysicalObjectName || code is 13 or 1168)
                return null;
            throw new Win32Exception(code);
        }
        return Encoding.Unicode.GetString(bytes, 0, length).Split('\0')[0];
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DeviceInfo
    {
        public int Size;
        public Guid ClassId;
        public uint DevInst;
        public nint Reserved;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern int QueryDosDeviceW(string name, [Out] char[] target, int length);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern nint SetupDiGetClassDevsW(nint classId, string? service, nint window, int flags);

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiEnumDeviceInfo(nint devices, uint index, ref DeviceInfo data);

    [DllImport("setupapi.dll", ExactSpelling = true, SetLastError = true)]
    private static extern bool SetupDiGetDeviceRegistryPropertyW(
        nint devices, ref DeviceInfo data, uint property, out uint kind, [Out] byte[] buffer, int length, out int required);

    [DllImport("setupapi.dll", ExactSpelling = true, SetLastError = true)]
    private static extern bool SetupDiSetDeviceRegistryPropertyW(
        nint devices, ref DeviceInfo data, uint property, byte[] buffer, int length);

    [DllImport("setupapi.dll")]
    private static extern bool SetupDiDestroyDeviceInfoList(nint devices);
}
