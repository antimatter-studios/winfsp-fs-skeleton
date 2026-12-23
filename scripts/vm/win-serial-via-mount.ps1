# win-serial-via-mount.ps1 -- a harness op: mount an image and check the
# volume serial number Windows shows for the drive, as `vol X:` prints it.
#
# -ExpectSerial is XXXX-XXXX, the first eight hex digits of the UUID the
# image's mkfs was given, so the expectation comes from the reference tool.
# -Lib is fs-windows-test-harness's scripts/vm/_lib.ps1 (Invoke-WithMount).
param(
    [Parameter(Mandatory=$true)] [string]$Lib,
    [Parameter(Mandatory=$true)] [string]$BinaryCmd,
    [Parameter(Mandatory=$true)] [string]$ReadyLine,
    [Parameter(Mandatory=$true)] [string]$Drive,
    [Parameter(Mandatory=$true)] [string]$ExpectSerial
)

. $Lib

$op = {
    param($DriveLetter)
    $out = (cmd.exe /c "vol ${DriveLetter}:" 2>&1) -join "`n"
    if ($out -notmatch '([0-9A-Fa-f]{4}-[0-9A-Fa-f]{4})') {
        throw "vol ${DriveLetter}: printed no serial number: $out"
    }
    if ($Matches[1] -ne $ExpectSerial) {
        throw "the volume serial number is $($Matches[1]), the image's UUID makes it $ExpectSerial"
    }
    Write-Output "ok ${DriveLetter}: serial $($Matches[1])"
}.GetNewClosure()
Invoke-WithMount -BinaryCmd $BinaryCmd -ReadyLine $ReadyLine -Drive $Drive -ScriptBlock $op
