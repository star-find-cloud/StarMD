# Create a fresh fixture directory, then run Check before and after previewing.
# The linked Markdown file is document.md. Edit ALPHA-SAVED without saving,
# compare the wide/narrow grid, click Count twice, then preview BRAVO.
# resources.md is a separate test. Serve only its synthetic web/ directory:
# python -m http.server 48139 --bind 127.0.0.1 --directory <fixture>/web
param(
    [Parameter(Mandatory)][ValidateSet('Create', 'Check')][string]$Action,
    [Parameter(Mandatory)][string]$Directory,
    [ValidateRange(1024, 65535)][int]$Port = 48139
)
$ErrorActionPreference = 'Stop'
$directoryPath = [IO.Path]::GetFullPath($Directory)
$source = Join-Path $directoryPath 'document.md'
$baseline = Join-Path $directoryPath 'original.bytes'

if ($Action -eq 'Create') {
    if (Test-Path -LiteralPath $directoryPath) {
        throw "Choose a new fixture directory: $directoryPath"
    }
    $web = Join-Path $directoryPath 'web'
    [void][IO.Directory]::CreateDirectory($web)
    $markdown = @'
# Preview acceptance

```html
<!doctype html>
<h1>ALPHA-SAVED</h1>
<style>
body { font: 20px system-ui; padding: 12px; }
main { display: grid; gap: 12px; grid-template-columns: 1fr 1fr; }
@media (max-width: 650px) { main { grid-template-columns: 1fr; } }
section { background: #e0f2fe; padding: 18px; }
</style>
<main><section>Grid left</section><section>Grid right</section></main>
<button id="count">Count 0</button>
<script>
let n = 0;
document.querySelector('#count').onclick = e => e.target.textContent = 'Count ' + ++n;
</script>
```

```html
<!doctype html>
<h1>BRAVO</h1>
<p>The second fence has no counter.</p>
```

```dart
void main() {}
```
'@
    # Keep trailing spaces and no final newline as additional byte witnesses.
    $markdown = ($markdown -replace '\r?\n', "`r`n") + "`r`n`r`nEnd.  "
    [IO.File]::WriteAllText($source, $markdown, [Text.UTF8Encoding]::new($true))
    [IO.File]::Copy($source, $baseline)

    $badge = '<svg xmlns="http://www.w3.org/2000/svg" width="240" height="40"><rect width="240" height="40" fill="lightblue"/><text x="12" y="26">RESOURCE</text></svg>'
    $neighbor = Join-Path $directoryPath 'neighbor.svg'
    [IO.File]::WriteAllText($neighbor, $badge.Replace('RESOURCE', 'NEIGHBOR LOADED'))
    [IO.File]::WriteAllText((Join-Path $web 'badge.svg'), $badge.Replace('RESOURCE', 'LOOPBACK LOADED'))
    $resources = @'
# Synthetic resource checks

```html
<!doctype html><title>Resources</title>
<h1>Resource checks</h1>
<p>Relative sibling <img src="neighbor.svg" alt="unavailable"></p>
<p>Absolute sibling <img src="FILE_URI" alt="unavailable"></p>
<p>Loopback <img src="http://127.0.0.1:PORT/badge.svg" alt="unavailable"></p>
```
'@
    $resources = $resources.Replace('FILE_URI', ([uri]$neighbor).AbsoluteUri).Replace(':PORT/', (':' + $Port + '/'))
    [IO.File]::WriteAllText((Join-Path $directoryPath 'resources.md'), $resources)
}

$before = [IO.File]::ReadAllBytes($baseline)
$after = [IO.File]::ReadAllBytes($source)
$decoded = [Text.UTF8Encoding]::new($false, $true).GetString($before)
if ($before.Length -lt 3 -or $before[0] -ne 239 -or $before[1] -ne 187 -or $before[2] -ne 191 -or
    $decoded -match '(?<!\r)\n|\r(?!\n)' -or !$decoded.EndsWith('End.  ') -or
    [regex]::Matches($decoded, '(?m)^```html\r$').Count -ne 2 -or
    [regex]::Matches($decoded, '(?m)^```dart\r$').Count -ne 1) {
    throw 'Unexpected baseline encoding, line endings or fence structure'
}
$equal = [System.Linq.Enumerable]::SequenceEqual[byte]($before, $after)
git diff --no-index --no-ext-diff --no-textconv --exit-code -- $baseline $source
$gitExit = $LASTEXITCODE
[pscustomobject]@{
    Action = $Action
    Document = $source
    ExpectedLength = $before.Length
    ActualLength = $after.Length
    BaselineSHA256 = (Get-FileHash -LiteralPath $baseline).Hash
    DocumentSHA256 = (Get-FileHash -LiteralPath $source).Hash
    BytesEqual = $equal
    GitDiffExit = $gitExit
} | ConvertTo-Json
if (!$equal -or $gitExit -ne 0) { throw 'Document differs from original bytes or Git diff failed' }
