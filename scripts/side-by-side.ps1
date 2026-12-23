#requires -Version 5.1
<#
.SYNOPSIS
  Add or remove one driver of the family on this machine, then check that
  each driver named in -StillWorks is whole and runs.

.DESCRIPTION
  Two drivers that share an identity value each install and pass alone, and
  break only together: installing or removing one takes the other with it.
  What each driver must have is read from identity/family.tsv beside this
  script. A driver is whole when its program runs, its service exists and
  can run, and its launcher registration, menu verb and Apps entry are there.
  Leaves drivers installed; run on a machine that is thrown away.
#>
[CmdletBinding()]
param(
    [ValidateSet('Add', 'Remove', 'Check')] [string]$Action = 'Check',
    [string]$Setup = '',
    [Parameter(Mandatory = $true)] [string[]]$StillWorks,
    [int]$TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'

$family = Import-Csv -Delimiter "`t" (Join-Path $PSScriptRoot '..\identity\family.tsv')

if ($Action -ne 'Check') {
    if (-not (Test-Path -LiteralPath $Setup)) { throw "no Setup.exe at '$Setup'" }
    $arguments = @('/quiet', '/norestart')
    if ($Action -eq 'Remove') { $arguments = @('/uninstall') + $arguments }
    $process = Start-Process -FilePath $Setup -ArgumentList $arguments -PassThru
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        $process.Kill()
        throw "$Setup did not finish within ${TimeoutSeconds}s"
    }
    if ($process.ExitCode -notin 0, 3010) { throw "$Setup $arguments exited $($process.ExitCode)" }
    Write-Host "side-by-side: ${Action}: $(Split-Path -Leaf $Setup)"
}

$problems = @()
foreach ($name in $StillWorks) {
    $driver = $family | Where-Object name -eq $name
    if (-not $driver) { throw "$name is not in identity/family.tsv" }

    $exe = Join-Path $env:ProgramFiles "$name\$($driver.exe)"
    if (Test-Path -LiteralPath $exe) {
        & $exe --help | Out-Null
        if ($LASTEXITCODE -ne 0) { $problems += "${name}: $($driver.exe) --help exited $LASTEXITCODE" }
    } else { $problems += "${name}: $exe is gone" }

    $service = Get-Service -Name $driver.service -ErrorAction SilentlyContinue
    if ($service) {
        try {
            if ($service.Status -ne 'Running') { Start-Service -Name $driver.service }
            (Get-Service -Name $driver.service).WaitForStatus('Running', '00:00:30')
        } catch { $problems += "${name}: the $($driver.service) service does not run: $_" }
    } else { $problems += "${name}: the $($driver.service) service is gone" }

    foreach ($key in @(
            "HKLM:\SOFTWARE\WOW6432Node\WinFsp\Services\$($driver.launcher)",
            "Registry::HKEY_CLASSES_ROOT\SystemFileAssociations\.img\shell\$($driver.verb)\command")) {
        if (-not (Test-Path -LiteralPath $key)) { $problems += "${name}: $key is gone" }
    }

    $entry = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') |
        ForEach-Object { Get-ChildItem $_ -ErrorAction SilentlyContinue } |
        Where-Object { (Get-ItemProperty -LiteralPath $_.PSPath).DisplayName -eq $name }
    if (-not $entry) { $problems += "${name}: its Apps entry is gone" }
}
if ($problems) { throw "side-by-side:`n  $($problems -join "`n  ")" }
Write-Host "side-by-side: PASS -- $($StillWorks -join ' and ') whole and running"
