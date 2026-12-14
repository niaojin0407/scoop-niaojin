# Leave the Windows sudo.exe command intact.
$root = Split-Path (Split-Path (Get-Command scoop.ps1 -CommandType ExternalScript).Source)
$sudo = Join-Path $root 'apps\sudo\current\sudo.ps1'
if (!(Test-Path -LiteralPath $sudo)) { throw 'Install main/sudo first.' }
if ($MyInvocation.ExpectingInput) { $input | & $sudo @args } else { & $sudo @args }
exit $LASTEXITCODE
