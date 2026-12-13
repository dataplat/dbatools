function Initialize-LocalDbApi {
    # Use the same version selection as the LocalDB proxy in Microsoft's msoledbsql.h.
    # The native API returns typed values even when SqlLocalDB.exe prints localized text.
    if ("Dataplat.Dbatools.LocalDb.NativeMethods" -as [type]) {
        return
    }

    $apiPath = $null
    $versions = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server Local DB\Installed Versions"
    $installed = Get-ChildItem -LiteralPath $versions -ErrorAction SilentlyContinue |
        Where-Object PSChildName -Match "^\d+\.\d+$" |
        Sort-Object { [version]$PSItem.PSChildName } -Descending
    foreach ($versionKey in $installed) {
        $apiPath = $versionKey.GetValue("InstanceAPIPath")
        if ($apiPath -and (Test-Path -LiteralPath $apiPath -PathType Leaf)) {
            break
        }
        $apiPath = $null
    }
    if (-not $apiPath) {
        throw "SQL Server Express LocalDB was not found. Install LocalDB to list its instances."
    }

    $splatApi = @{
        Namespace        = "Dataplat.Dbatools.LocalDb"
        Name             = "NativeMethods"
        ErrorAction      = "Stop"
        MemberDefinition = @"
        // LocalDBGetInstances fills an array of 129-character UTF-16 buffers.
        private const int NameLength = 129;
        private const string Library = @"$apiPath";

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        private static extern int LocalDBGetInstances([Out] byte[] names, ref int count);

        public static string[] GetNames() {
            int count = 0;
            // Some versions return LOCALDB_ERROR_INSUFFICIENT_BUFFER on the sizing call.
            int result = LocalDBGetInstances(null, ref count);
            if (result != unchecked((int)0x89C50114)) Marshal.ThrowExceptionForHR(result);
            if (count == 0) return new string[0];

            int stride = NameLength * sizeof(char);
            byte[] buffer = new byte[count * stride];
            Marshal.ThrowExceptionForHR(LocalDBGetInstances(buffer, ref count));
            string[] names = new string[count];
            for (int i = 0; i < count; i++) {
                string name = System.Text.Encoding.Unicode.GetString(buffer, i * stride, stride);
                names[i] = name.Substring(0, name.IndexOf('\0'));
            }
            return names;
        }

        // LocalDBInstanceInfo uses 4-byte alignment for FILETIME (two DWORDs).
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)]
        public struct InstanceInfo {
            public int Size;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = NameLength)] public string Name;
            public bool Exists, ConfigurationCorrupted, IsRunning;
            public int Major, Minor, Build, Revision;
            public long LastStartUtc;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Connection;
            public bool IsShared;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = NameLength)] public string SharedName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 187)] public string OwnerSid;
            public bool IsAutomatic;
        }

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, PreserveSig = false,
            CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern void LocalDBGetInstanceInfo(string name, out InstanceInfo info, int size);

        public static InstanceInfo GetInfo(string name) {
            InstanceInfo info;
            LocalDBGetInstanceInfo(name, out info, Marshal.SizeOf(typeof(InstanceInfo)));
            return info;
        }
"@
    }
    Add-Type @splatApi
}
