using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Microsoft.Win32;

internal static class UninstallLauncher
{
    [STAThread]
    private static int Main()
    {
        try
        {
            const string registration = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\StarMD";
            var code = Registry.GetValue(registration, "ProductCode", null) as string;
            Guid product;
            if (!Guid.TryParseExact(code, "B", out product))
                throw new InvalidOperationException("未找到已安装的 StarMD。");
            // Exit before Windows Installer removes this executable.
            Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "msiexec.exe"),
                "/x " + product.ToString("B") + " /qf /norestart") { UseShellExecute = false });
            return 0;
        }
        catch (Exception e)
        {
            MessageBox.Show(e.Message, "卸载 StarMD", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}

internal static class StarMDCleanup
{
    private const string VaultPrefix = "StarMD/v1/v1.";
    private const int NotFound = 1168;

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern int MsiQueryProductState(string product);

    [StructLayout(LayoutKind.Sequential)]
    private struct CredentialHeader
    {
        public uint Flags;
        public uint Type;
        public IntPtr Target;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredEnumerate(string filter, uint flags, out uint count, out IntPtr entries);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredDelete(string target, uint type, uint flags);
    [DllImport("advapi32.dll")]
    private static extern void CredFree(IntPtr buffer);

    [STAThread]
    private static int Main(string[] args)
    {
        Application.EnableVisualStyles();
        try
        {
            Guid product;
            if (args.Length != 2 || args[0] != "--clean-after-remove" ||
                !Guid.TryParseExact(args[1], "B", out product)) return 1;

            // This action runs in the interactive MSI client after ExecuteAction succeeds.
            int state = MsiQueryProductState(product.ToString("B").ToUpperInvariant());
            if (state != -1 && state != 2)
                throw new InvalidOperationException("程序仍在安装状态，个人数据已保留。");
            while (true)
            {
                try
                {
                    if (Process.GetProcessesByName("starmd").Any(p => p.SessionId == Process.GetCurrentProcess().SessionId))
                        throw new IOException("请关闭当前会话中的 StarMD 后重试。");
                    ClearPrivateFiles(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));
                    ClearCredentials(VaultPrefix);
                    return 0;
                }
                catch (Exception e)
                {
                    if (MessageBox.Show("程序已卸载，个人数据尚未全部清理。\n" + e.Message, "StarMD",
                        MessageBoxButtons.RetryCancel, MessageBoxIcon.Warning) != DialogResult.Retry) return 1;
                }
            }
        }
        catch (Exception e)
        {
            MessageBox.Show(e.Message, "卸载 StarMD", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    internal static void ClearCredentials(string prefix)
    {
        if (!prefix.StartsWith(VaultPrefix, StringComparison.Ordinal) || prefix.Contains("*"))
            throw new ArgumentException("Invalid credential namespace.");
        uint count;
        IntPtr entries;
        if (!CredEnumerate(prefix + "*", 0, out count, out entries))
        {
            int error = Marshal.GetLastWin32Error();
            if (error != NotFound) throw new Win32Exception(error);
            return;
        }
        try
        {
            for (int i = 0; i < count; ++i)
            {
                IntPtr item = Marshal.ReadIntPtr(entries, i * IntPtr.Size);
                var header = (CredentialHeader)Marshal.PtrToStructure(item, typeof(CredentialHeader));
                string target = Marshal.PtrToStringUni(header.Target);
                if (header.Type != 1 || !target.StartsWith(prefix, StringComparison.Ordinal)) continue;
                if (!CredDelete(target, header.Type, 0))
                {
                    int error = Marshal.GetLastWin32Error();
                    if (error != NotFound) throw new Win32Exception(error);
                }
            }
        }
        finally { CredFree(entries); }
    }

    // No workspace paths, catalog entries, or paths from a caller's environment
    // variables are used as deletion targets. Reject directory junctions.
    internal static void ClearPrivateFiles(string localAppData)
    {
        if (String.IsNullOrEmpty(localAppData) || !Path.IsPathRooted(localAppData))
            throw new IOException("无法确定当前用户的数据目录。");
        var app = new DirectoryInfo(Path.Combine(localAppData, "StarMD"));
        if (!SafeDirectory(app)) return;
        var managed = new DirectoryInfo(Path.Combine(app.FullName, ".workspace-managed"));
        if (SafeDirectory(managed))
        {
            RemoveFiles(managed, @"^preferences\.json(?:\.lock)?$");
            var wiki = new DirectoryInfo(Path.Combine(managed.FullName, "wiki"));
            if (SafeDirectory(wiki))
            {
                foreach (var root in wiki.EnumerateDirectories())
                {
                    if (!Regex.IsMatch(root.Name, "^[a-f0-9]{64}$") || !SafeDirectory(root)) continue;
                    const string databases = @"^(?:[\w-]+\.sqlite(?:-wal|-shm|-journal)?|pending\.json|[a-f0-9]{32}\.json|workspace\.lock)$";
                    RemoveFiles(root, databases);
                    foreach (var dir in root.EnumerateDirectories())
                    {
                        if (dir.Name != "bootstrap" && !dir.Name.StartsWith("review-", StringComparison.Ordinal)) continue;
                        if (!SafeDirectory(dir)) continue;
                        RemoveFiles(dir, dir.Name == "bootstrap"
                            ? @"^(?:job\.json|job\.next|lock|[a-f0-9]{64}\.json(?:\.next)?)$" : databases);
                        RemoveEmpty(dir);
                    }
                    RemoveEmpty(root);
                }
                RemoveEmpty(wiki);
            }
        }
        var locks = new DirectoryInfo(Path.Combine(app.FullName, "oauth-locks"));
        if (SafeDirectory(locks))
        {
            RemoveFiles(locks, @"^v1\.chatgpt\.[a-f0-9]{64}\.lock$");
            RemoveEmpty(locks);
        }
    }

    private static bool SafeDirectory(DirectoryInfo dir)
    {
        FileAttributes attrs;
        try { attrs = File.GetAttributes(dir.FullName); }
        catch (DirectoryNotFoundException) { return false; }
        catch (FileNotFoundException) { return false; }
        if ((attrs & FileAttributes.ReparsePoint) != 0 || (attrs & FileAttributes.Directory) == 0)
            throw new IOException("数据目录包含链接或类型异常，已停止清理。");
        return true;
    }

    private static void RemoveFiles(DirectoryInfo dir, string pattern)
    {
        foreach (var file in dir.EnumerateFiles())
            if (Regex.IsMatch(file.Name, pattern) && (file.Attributes & FileAttributes.ReparsePoint) == 0)
                file.Delete();
    }

    private static void RemoveEmpty(DirectoryInfo dir)
    {
        if (!dir.EnumerateFileSystemInfos().Any()) dir.Delete(false);
    }
}
