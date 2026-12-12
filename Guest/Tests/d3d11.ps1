$ErrorActionPreference='Stop'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WBD3D11 {
 [DllImport("d3d11.dll", CallingConvention=CallingConvention.StdCall)]
 static extern int D3D11CreateDevice(IntPtr adapter, uint type, IntPtr software,
     uint flags, [In] uint[] levels, uint count, uint sdkVersion,
     out IntPtr device, out uint actual, out IntPtr context);
 public static string Device(){
   IntPtr device=IntPtr.Zero,context=IntPtr.Zero;
   try {
     uint feature;
     uint[] levels={0xb100,0xb000,0xa100,0xa000};
     int hr=D3D11CreateDevice(IntPtr.Zero,1,IntPtr.Zero,32,levels,(uint)levels.Length,7,
                             out device,out feature,out context);
     Marshal.ThrowExceptionForHR(hr);
     if(device==IntPtr.Zero||context==IntPtr.Zero) throw new InvalidOperationException("No D3D device");
     return "D3D_DRIVER_TYPE_HARDWARE level 0x"+feature.ToString("x");
   } finally {
     if(context!=IntPtr.Zero)Marshal.Release(context);
     if(device!=IntPtr.Zero)Marshal.Release(device);
   }
 }
}
'@
[WBD3D11]::Device()
