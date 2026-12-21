<#
.SYNOPSIS
  Fail a release build when installer/build.ps1 has no WinFsp SHA256 pin.

.DESCRIPTION
  Reads $WinFspSha256 from build.ps1 next to this script and throws when it
  is missing or empty. The release workflow runs this before building or
  uploading the installer; set the pin with
  installer/update-winfsp-pin.sh --apply.
#>

$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$buildPs1  = Join-Path $scriptDir 'build.ps1'

if (-not (Test-Path $buildPs1)) {
    throw "build.ps1 not found at $buildPs1"
}

$content = Get-Content $buildPs1 -Raw
$match = [regex]::Match($content, '(?m)^\s*\$WinFspSha256\s*=\s*[''"]([^''"]*)[''"]')
if (-not $match.Success -or [string]::IsNullOrWhiteSpace($match.Groups[1].Value)) {
    throw '$WinFspSha256 is empty in installer/build.ps1; run installer/update-winfsp-pin.sh --apply to set the WinFsp SHA256 pin before releasing.'
}
