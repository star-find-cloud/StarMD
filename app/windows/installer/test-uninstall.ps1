#requires -Version 7.4
# Run against the built helper and only freshly generated test data.
$ErrorActionPreference = 'Stop'
$build = (Resolve-Path (Join-Path $PSScriptRoot '../../build/msi/with-uninstaller')).Path
$type = [Reflection.Assembly]::LoadFile((Join-Path $build 'Cleanup.exe')).GetType('StarMDCleanup', $true)
$flags = [Reflection.BindingFlags]'Static, NonPublic'
$clean = $type.GetMethod('ClearPrivateFiles', $flags)
$fixture = (New-Item -ItemType Directory -Path (Join-Path $build ('test-' + [Guid]::NewGuid().ToString('N')))).FullName
$app = 'StarMD'
$managed = "$app/.workspace-managed"
$wiki = "$managed/wiki/" + ('a' * 64)
$preserved = @(
    "$app/workspace/我创建的.md", "$app/workspace/sub/第二份.markdown",
    "$app/workspace/.starmd/wiki.sqlite", "$managed/repo-123/本地仓库.md",
    "$managed/.starmd-trash-test/回收站.md", "$managed/document-drafts.json",
    "$managed/merges.json", "$managed/workspaces.json", "$managed/linked-documents/local.json",
    'external/引用.md', 'external/.starmd/wiki.sqlite', "$wiki/也要保留.md"
)
$private = @("$managed/preferences.json", "$managed/preferences.json.lock", "$wiki/runtime.sqlite",
    "$wiki/runtime.sqlite-wal", "$wiki/runtime.sqlite-shm", "$wiki/review-test/ours-checkpoint.sqlite",
    "$wiki/bootstrap/job.json", "$app/oauth-locks/v1.chatgpt.$('b' * 64).lock")
$original = @{}
foreach ($item in $preserved + $private) {
    $file = Join-Path $fixture $item
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file)) | Out-Null
    [IO.File]::WriteAllText($file, "# $item`r`n" + [Guid]::NewGuid())
    $original[$item] = (Get-FileHash -LiteralPath $file).Hash
}
$clean.Invoke($null, @($fixture))
$clean.Invoke($null, @($fixture))
foreach ($item in $preserved) {
    if ((Get-FileHash -LiteralPath (Join-Path $fixture $item)).Hash -ne $original[$item]) { throw $item }
}
foreach ($item in $private) {
    if (Test-Path -LiteralPath (Join-Path $fixture $item)) { throw $item }
}
$cacheLink = Join-Path $fixture "$wiki/review-junction"
New-Item -ItemType Junction -Path $cacheLink -Target (Join-Path $fixture external) | Out-Null
$rejected = $false
try { $clean.Invoke($null, @($fixture)) } catch [System.Management.Automation.MethodInvocationException] {
    $rejected = $_.Exception.GetBaseException() -is [IO.IOException]
}
if (!$rejected -or (Get-FileHash (Join-Path $fixture 'external/引用.md')).Hash -ne $original['external/引用.md']) {
    throw 'Junction boundary check failed.'
}
Write-Output "Verified $($preserved.Count) preserved files, $($private.Count) removed private files, idempotence, and junction refusal."
