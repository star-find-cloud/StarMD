using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using System.Windows;
using System.Windows.Interop;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

// Windows Debug experiment. Uses the installed VS SDK; no SDK redistribution.
internal static class PreviewHost {
    [STAThread]
    public static int Main(string[] args) {
        try {
            var sdk = File.ReadAllText(Assembly.GetExecutingAssembly().Location + ".sdk");
            AppDomain.CurrentDomain.AssemblyResolve += (sender, e) => {
                string name = new AssemblyName(e.Name).Name;
                if (name != "Microsoft.Web.WebView2.Core" && name != "Microsoft.Web.WebView2.Wpf")
                    return null;
                return Assembly.LoadFrom(Path.Combine(sdk, name + ".dll"));
            };
            var owner = Process.GetProcessById(int.Parse(args[0]));
            if (owner.MainWindowHandle == IntPtr.Zero ||
                !string.Equals(owner.MainModule.FileName, Path.Combine(
                    AppDomain.CurrentDomain.BaseDirectory, "starmd.exe"), StringComparison.OrdinalIgnoreCase))
                return 2;
            using (var input = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8))
                return Show(owner, args[1], input.ReadToEnd(), sdk);
        } catch (Exception e) {
            Console.Error.WriteLine("preview startup: " + e.GetType().Name);
            return 1;
        }
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static int Show(Process owner, string title, string html, string sdk) {
        CoreWebView2Environment.SetLoaderDllFolderPath(sdk);
        var view = new WebView2 { AllowExternalDrop = false };
        var window = new Window {
            Title = title, Width = 720, Height = 520, Content = view,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = true
        };
        new WindowInteropHelper(window).Owner = owner.MainWindowHandle;
        int result = 0;
        bool closed = false;
        window.Closed += (s, e) => { closed = true; view.Dispose(); };
        window.Loaded += async (s, e) => {
            try {
                var profile = Path.Combine(Environment.GetFolderPath(
                    Environment.SpecialFolder.LocalApplicationData), "StarMD", "HtmlPreviewDebug");
                var env = await CoreWebView2Environment.CreateAsync(null, profile);
                if (closed) return;
                await view.EnsureCoreWebView2Async(env);
                if (closed) return;
                var core = view.CoreWebView2;
                core.Settings.AreDevToolsEnabled = false;
                core.Settings.AreDefaultContextMenusEnabled = false;
                core.Settings.AreDefaultScriptDialogsEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;
                core.Settings.AreHostObjectsAllowed = false;
                core.Settings.IsWebMessageEnabled = false;
                core.Settings.IsPasswordAutosaveEnabled = false;
                core.Settings.IsGeneralAutofillEnabled = false;
                core.NewWindowRequested += (sender, ev) => ev.Handled = true;
                core.PermissionRequested += (sender, ev) => ev.State = CoreWebView2PermissionState.Deny;
                core.DownloadStarting += (sender, ev) => ev.Cancel = true;
                bool initial = true;
                core.NavigationStarting += (sender, ev) => {
                    // NavigateToString can announce a data URI before committing
                    // an about:blank document. Only the host starts this navigation.
                    ev.Cancel = !initial;
                    initial = false;
                };
                core.FrameNavigationStarting += (sender, ev) => ev.Cancel = true;
                core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
                core.WebResourceRequested += (sender, ev) => {
                    var scheme = new Uri(ev.Request.Uri).Scheme;
                    if (scheme != "about" && scheme != "data") {
                        ev.Response = env.CreateWebResourceResponse(null, 403, "Blocked", "");
                        Console.Error.WriteLine("preview blocked: " + ev.ResourceContext);
                    }
                };
                const string policy = "default-src 'none'; base-uri 'none'; form-action 'none'; " +
                    "style-src 'unsafe-inline'; script-src 'unsafe-inline'";
                string prefix = "<!doctype html><meta charset=utf-8>" +
                    "<meta http-equiv=\"Content-Security-Policy\" content=\"" + policy + "\">";
                core.NavigateToString(prefix + html);
            } catch (Exception ex) {
                if (!closed) {
                    Console.Error.WriteLine("preview initialization: " + ex.GetType().Name);
                    result = 3;
                    window.Close();
                }
            }
        };
        window.ShowDialog();
        return result;
    }
}
