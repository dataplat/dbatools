function Initialize-LocalDbApi {
    # Use the same version selection as the LocalDB proxy in Microsoft's msoledbsql.h.
    # The native API returns typed values even when SqlLocalDB.exe prints localized text.
    # Returns the compiled type that wraps the instance API DLL of the newest installed version.
    # The type name carries that version, so installing a newer LocalDB in the same session
    # compiles a wrapper for the new DLL instead of reusing the one of the older version.
    $newest = Get-LocalDbInstalledVersion | Where-Object IsValid | Select-Object -First 1
    if (-not $newest) {
        throw "SQL Server Express LocalDB was not found. Install LocalDB, for example with Install-DbaLocalDb, to manage its instances."
    }

    $typeSuffix = "V$($newest.Version.Major)_$($newest.Version.Minor)"
    $typeName = "Dataplat.Dbatools.LocalDb.NativeMethods$typeSuffix"
    $apiType = $typeName -as [type]
    if ($apiType) {
        return $apiType
    }

    $apiPath = $newest.ApiPath
    $splatApi = @{
        Namespace        = "Dataplat.Dbatools.LocalDb"
        Name             = "NativeMethods$typeSuffix"
        ErrorAction      = "Stop"
        MemberDefinition = @"
        // LocalDBGetInstances fills an array of 129-character UTF-16 buffers.
        private const int NameLength = 129;
        private const string Library = @"$apiPath";
        private const int InsufficientBuffer = unchecked((int)0x89C50114);
        private const int UnknownInstance = unchecked((int)0x89C50107);
        private const int WaitTimeout = unchecked((int)0x89C50115);
        private const int InstanceStopFailed = unchecked((int)0x89C5010F);
        private const int TruncateMessage = 1;

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        private static extern int LocalDBGetInstances([Out] byte[] names, ref int count);

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBFormatMessage(int result, int flags, int languageId, System.Text.StringBuilder message, ref int size);

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBCreateInstance(string version, string name, int flags);

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBDeleteInstance(string name, int flags);

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBStartInstance(string name, int flags, System.Text.StringBuilder connection, ref int size);

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBStopInstance(string name, int flags, uint timeout);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(
            string path, uint access, System.IO.FileShare share, IntPtr security, System.IO.FileMode mode, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandleEx(Microsoft.Win32.SafeHandles.SafeFileHandle file,
            int infoClass, [Out] byte[] info, int size);

        // LocalDB can reuse the instance folder, but recreates master.mdf. Read only
        // metadata, even while SQL Server has the file open, and close before prompting.
        public static string GetMasterFileId(string name) {
            string path = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                @"Microsoft\Microsoft SQL Server Local DB\Instances", name, "master.mdf");
            const int FileIdInfo = 18;
            // FILE_ID_INFO contains an 8-byte volume serial number and a 16-byte file ID.
            byte[] id = new byte[24];
            using (var file = CreateFile(path, 0, System.IO.FileShare.ReadWrite | System.IO.FileShare.Delete,
                IntPtr.Zero, System.IO.FileMode.Open, 0, IntPtr.Zero)) {
                if (file.IsInvalid || !GetFileInformationByHandleEx(file, FileIdInfo, id, id.Length)) {
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                }
                return BitConverter.ToString(id);
            }
        }

        // Turns a failed HRESULT into an exception that carries the LocalDB message text.
        private static void Check(int result) {
            if (result >= 0) return;
            throw new COMException(GetMessage(result), result);
        }

        public static string GetMessage(int result) {
            System.Text.StringBuilder message = new System.Text.StringBuilder(1024);
            int size = message.Capacity;
            if (LocalDBFormatMessage(result, TruncateMessage, 0, message, ref size) >= 0) {
                return message.ToString().Trim();
            }
            return String.Format("LocalDB error 0x{0:X8}.", result);
        }

        public static string[] GetNames() {
            int count = 0;
            // Some versions return LOCALDB_ERROR_INSUFFICIENT_BUFFER on the sizing call.
            int result = LocalDBGetInstances(null, ref count);
            if (result != InsufficientBuffer) Check(result);
            if (count == 0) return new string[0];

            int stride = NameLength * sizeof(char);
            byte[] buffer = new byte[count * stride];
            Check(LocalDBGetInstances(buffer, ref count));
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

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int LocalDBGetInstanceInfo(string name, out InstanceInfo info, int size);

        // A missing instance is reported with Exists set to false, whether LocalDB answers
        // S_OK with bExists FALSE or LOCALDB_ERROR_UNKNOWN_INSTANCE.
        public static InstanceInfo GetInfo(string name) {
            InstanceInfo info;
            int result = LocalDBGetInstanceInfo(name, out info, Marshal.SizeOf(typeof(InstanceInfo)));
            if (result == UnknownInstance) return new InstanceInfo();
            Check(result);
            return info;
        }

        // An existing instance of an equal or higher version is not an error for LocalDB.
        public static void Create(string version, string name) {
            Check(LocalDBCreateInstance(version, name, 0));
        }

        public static void Delete(string name) {
            Check(LocalDBDeleteInstance(name, 0));
        }

        // Returns the named pipe of the started instance.
        public static string Start(string name) {
            int size = 260;
            System.Text.StringBuilder connection = new System.Text.StringBuilder(size);
            int result = LocalDBStartInstance(name, 0, connection, ref size);
            if (result == InsufficientBuffer) {
                connection = new System.Text.StringBuilder(size);
                result = LocalDBStartInstance(name, 0, connection, ref size);
            }
            Check(result);
            return connection.ToString();
        }

        // Flags: 1 kills the process (LOCALDB_SHUTDOWN_KILL_PROCESS), 2 shuts down WITH NOWAIT
        // (LOCALDB_SHUTDOWN_WITH_NOWAIT). A timeout of 0 returns without waiting.
        // Returns false when the instance did not stop within the timeout: LocalDB answers
        // LOCALDB_ERROR_WAIT_TIMEOUT then, also right away for a timeout of 0, and documents
        // LOCALDB_ERROR_INSTANCE_STOP_FAILED for a stop that did not complete in time.
        public static bool Stop(string name, int flags, uint timeout) {
            int result = LocalDBStopInstance(name, flags, timeout);
            if (result == WaitTimeout || result == InstanceStopFailed) return false;
            Check(result);
            return true;
        }
"@
    }
    Add-Type @splatApi
    $typeName -as [type]
}
