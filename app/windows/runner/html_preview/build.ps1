# Build the local Windows Debug experiment against the installed VS assemblies.
$ErrorActionPreference = 'Stop'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$visualStudio = & $vswhere -latest -products '*' -property installationPath
if (!$visualStudio) { throw 'Visual Studio was not found.' }
$sdk = Join-Path $visualStudio 'Common7/IDE/PrivateAssemblies'
$wpf = Join-Path $env:windir 'Microsoft.NET/Framework64/v4.0.30319/WPF'
$compiler = Join-Path $visualStudio 'MSBuild/Current/Bin/Roslyn/csc.exe'
$debugDir = Join-Path $PSScriptRoot '../../../build/windows/x64/runner/Debug'
$null = New-Item -ItemType Directory -Force -Path $debugDir
$out = Join-Path $debugDir 'StarMD.HtmlPreview.exe'
& $compiler /nologo /target:winexe /platform:x64 "/out:$out" `
    "/r:$wpf/PresentationCore.dll" "/r:$wpf/PresentationFramework.dll" "/r:$wpf/WindowsBase.dll" `
    "/r:$sdk/Microsoft.Web.WebView2.Core.dll" "/r:$sdk/Microsoft.Web.WebView2.Wpf.dll" `
    (Join-Path $PSScriptRoot 'PreviewHost.cs')
if ($LASTEXITCODE) { exit $LASTEXITCODE }
[IO.File]::WriteAllText("$out.sdk", $sdk)
Write-Output $out
