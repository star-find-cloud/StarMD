#requires -Version 7.4
param([Parameter(Mandatory)][string]$Msi)
$ErrorActionPreference = 'Stop'
$path = (Resolve-Path -LiteralPath $Msi).Path
$installer = New-Object -ComObject WindowsInstaller.Installer
$db = $installer.OpenDatabase($path, 0)

function Read-ActionSequence($table) {
    $view = $db.OpenView("SELECT ``Action``, ``Condition``, ``Sequence`` FROM ``$table`` ORDER BY ``Sequence``")
    $null = $view.Execute()
    $actions = @{}
    while ($row = $view.Fetch()) {
        $actions[$row.StringData(1)] = @{ Condition = $row.StringData(2); Order = $row.IntegerData(3) }
    }
    $null = $view.Close()
    return $actions
}

$ui = Read-ActionSequence 'InstallUISequence'
$execute = Read-ActionSequence 'InstallExecuteSequence'
if ($execute.RemoveExistingProducts.Order -le $execute.InstallInitialize.Order -or
    $execute.RemoveExistingProducts.Order -ge $execute.ProcessComponents.Order) {
    throw 'The old installation must be removed inside the rollback transaction before processing components.'
}

# Open isolated costing sessions. Never run ExecuteAction, InstallInitialize or any removal action.
function Test-InstallPlan($session, $actions, $scenario, $expectedFolder) {
    if ($scenario -eq 'explicit') { $session.Property('INSTALLFOLDER') = $expectedFolder }
    $steps = 'FindRelatedProducts','AppSearch','SetINSTALLFOLDER','CostInitialize','FileCost','CostFinalize'
    if ($actions -eq $ui) { $steps += 'SetStarMDAction','SetStarMDWelcomeText' }
    foreach ($step in $steps | Sort-Object { $actions[$_].Order }) {
        if (!$actions[$step]) { throw "Missing action $step" }
        if ($step -eq 'FindRelatedProducts' -and $scenario -ne 'installed') { continue }
        if ($step -eq 'AppSearch' -and $scenario -ne 'installed') {
            # An orphaned uninstall key alone must not turn a fresh install into an upgrade.
            $session.Property('ST_ARP_LOCATION') = 'C:\Old StarMD\'
            $session.Property('ST_ARP_VERSION') = '0.6.4.15'
            if ($scenario -ne 'fresh') { $session.Property('WIX_UPGRADE_DETECTED') = [guid]::NewGuid().ToString('B') }
            continue
        }
        $condition = $actions[$step].Condition
        if ($condition -and $session.EvaluateCondition($condition) -eq 0) { continue }
        if ($session.DoAction($step) -ne 1) { throw "Failed to run $step" }
    }
    $folder = $session.Property('INSTALLFOLDER')
    if ($scenario -eq 'installed') {
        $registered = Get-ItemProperty 'HKLM:/Software/Microsoft/Windows/CurrentVersion/Uninstall/StarMD' -ErrorAction SilentlyContinue
        if (!$registered -or $session.Property('WIX_DOWNGRADE_DETECTED') -or
            $registered.ProductCode -eq $session.Property('ProductCode')) { return }
        if ($registered.ProductCode -notin $session.Property('WIX_UPGRADE_DETECTED').Split(';')) {
            throw 'The installed StarMD product was not detected.'
        }
        $expectedFolder = $registered.InstallLocation
    }
    if ($scenario -eq 'fresh') { $expectedFolder = Join-Path $session.Property('ProgramFiles64Folder') 'StarMD\' }
    if ($folder -ne $expectedFolder) { throw "$scenario expected $expectedFolder but got $folder" }
    if ($actions -eq $ui) {
        $label = if ($scenario -eq 'fresh') { '安装' } else { '升级' }
        if ($session.Property('StarMDAction') -ne $label) { throw "Incorrect action for $scenario" }
        if ($scenario -ne 'fresh' -and !$session.Property('StarMDWelcomeText').Contains($session.Property('ST_ARP_VERSION'))) {
            throw 'Missing installed version in the upgrade welcome text.'
        }
    }
    Write-Output "$scenario -> $folder"
}

foreach ($actions in $ui,$execute) {
    foreach ($scenario in 'fresh','upgrade','explicit','installed') {
        $session = $installer.OpenPackage($path, 1)
        try {
            $folder = if ($scenario -eq 'explicit') { 'C:\Custom StarMD\' } else { 'C:\Old StarMD\' }
            Test-InstallPlan $session $actions $scenario $folder
        } finally {
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($session)
        }
    }
}
