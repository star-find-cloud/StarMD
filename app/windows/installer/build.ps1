#requires -Version 7.4
param(
    [string]$Wix,
    [string]$UiExtension,
    [string]$CrtDir
)
$ErrorActionPreference = 'Stop'
$app = (Get-Item $PSScriptRoot).Parent.Parent.FullName
$build = Join-Path $app 'build'
$release = (Resolve-Path (Join-Path $build 'windows/x64/runner/Release')).Path
$stage = (New-Item -Force -ItemType Directory -Path (Join-Path $build 'msi/with-uninstaller')).FullName
if (!$Wix) { $Wix = Join-Path $build 'packaging-tools/wix/wix.exe' }
if (!$UiExtension) {
    $UiExtension = Join-Path (Split-Path $Wix) '.wix/extensions/WixToolset.UI.wixext/5.0.2/wixext5/WixToolset.UI.wixext.dll'
}
if (!$CrtDir) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    $crt = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    if (!$crt) { throw 'Visual C++ x64 redistributable directory not found.' }
    $CrtDir = $crt.FullName
}

$license = Get-Content -Encoding utf8 -Raw -LiteralPath (Join-Path (Split-Path $app) 'LICENSE.md')
$rtf = [regex]::Replace(($license -replace '\r\n?', "`n"), '[^\x20-\x7e]|[\\{}]', {
    param($match)
    $code = [int][char]$match.Value
    if ($code -eq 10) { return '\par ' }
    if ($code -in 92,123,125) { return '\' + $match.Value }
    if ($code -gt 32767) { $code -= 65536 }
    return '\u{0}?' -f $code
})
$licensePath = Join-Path $stage 'license.rtf'
# RichEdit consumes the final paragraph mark when reading the document.
[IO.File]::WriteAllText($licensePath, '{\rtf1\ansi\uc1 ' + $rtf + '\par}', [Text.Encoding]::ASCII)

$compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
$icon = (Resolve-Path (Join-Path $PSScriptRoot '../runner/resources/app_icon.ico')).Path
foreach ($program in @(@('UninstallLauncher','Uninstall.exe'), @('StarMDCleanup','Cleanup.exe'))) {
    $path = Join-Path $stage $program[1]
    & $compiler /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 "/win32icon:$icon" "/main:$($program[0])" "/out:$path" /reference:System.Windows.Forms.dll (Join-Path $PSScriptRoot 'Uninstall.cs')
    if ($LASTEXITCODE) { throw "Could not compile $($program[0])." }
}
$version = (Get-Item (Join-Path $release 'starmd.exe')).VersionInfo.ProductVersion.Split('+')[0]
$output = Join-Path $stage "StarMD-$version-windows-x64.msi"
& $Wix build (Join-Path $PSScriptRoot 'StarMD.wxs') -arch x64 -ext $UiExtension -culture zh-CN -loc (Join-Path $PSScriptRoot 'StarMD.zh-CN.wxl') -d "ReleaseDir=$release" -d "CrtDir=$CrtDir" -d "LicenseRtf=$licensePath" -d "Uninstaller=$stage\Uninstall.exe" -d "CleanupTool=$stage\Cleanup.exe" -intermediateFolder (Join-Path $stage 'obj') -pdbtype none -o $output
if ($LASTEXITCODE) { throw 'WiX failed to build the installer.' }

# Read the shipped dialog through RichEdit so a malformed escape fails the build.
$installer = New-Object -ComObject WindowsInstaller.Installer
$database = $installer.OpenDatabase($output, 0)
$shortcuts = $database.OpenView('SELECT `Shortcut`, `Target`, `Icon_`, `WkDir` FROM `Shortcut`')
$shortcuts.Execute()
$targets = @{ DesktopShortcut = '[#StarMDExecutable]'; StartMenuShortcut = '[#StarMDExecutable]'; RemoveShortcut = '[#StarMDUninstaller]' }
while ($shortcut = $shortcuts.Fetch()) {
    $id = $shortcut.StringData(1)
    if ($targets.ContainsKey($id)) {
        if ($shortcut.StringData(2) -cne $targets[$id] -or $shortcut.StringData(3) -cne 'StarMD.ico' -or $shortcut.StringData(4) -cne 'INSTALLFOLDER') {
            throw "Shortcut $id must resolve to its installed executable with the project icon."
        }
        $targets.Remove($id)
    }
}
$shortcuts.Close()
if ($targets.Count) { throw "Missing MSI shortcuts: $($targets.Keys -join ', ')" }
$view = $database.OpenView("SELECT ``Text`` FROM ``Control`` WHERE ``Dialog_``='LicenseAgreementDlg' AND ``Type``='ScrollableText'")
$view.Execute()
$record = $view.Fetch()
Add-Type -AssemblyName System.Windows.Forms
$viewer = [Windows.Forms.RichTextBox]::new()
try {
    $viewer.Rtf = $record.StringData(1)
    if (($viewer.Text -replace '\r\n?', "`n") -cne ($license -replace '\r\n?', "`n")) {
        throw 'The license displayed by the MSI differs from LICENSE.md.'
    }
} finally {
    $viewer.Dispose()
    $view.Close()
}
Write-Output $output
