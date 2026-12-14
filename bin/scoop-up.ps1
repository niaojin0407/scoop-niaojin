# Run the entire maintenance job from a snapshot outside apps and shims.
[CmdletBinding()]
param([switch]$NoCleanup,[switch]$CoreOnly,[switch]$PatchOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path (Get-Command scoop.ps1 -CommandType ExternalScript).Source)
$state = Join-Path $root 'persist\scoop-tools'
$patchName = 'scoop-shortcuts-folder.patch'
$stamp = Get-Date -Format yyyyMMdd-HHmmss-fff
if (!(Test-Path (Join-Path $PSScriptRoot '.worker'))) {
    $work = Join-Path $state ("runs\" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    Copy-Item -LiteralPath $PSCommandPath,(Join-Path $PSScriptRoot $patchName) -Destination $work
    New-Item -ItemType File -Path "$work\.worker" | Out-Null
    try { & "$work\scoop-up.ps1" @PSBoundParameters }
    catch { Write-Warning "Recovery copy: $work"; throw }
    foreach ($name in 'scoop-up.ps1',$patchName,'.worker') {
        [IO.File]::Delete((Join-Path $work $name))
    }
    [IO.Directory]::Delete($work)
    return
}
$patch = Join-Path $PSScriptRoot $patchName
$repo = Join-Path $root 'apps\scoop\current'
$cli = Join-Path $root 'shims\scoop.cmd'
$file = 'lib/shortcuts.ps1'
function Invoke-RepoGit {
    & git -C $repo @args
    if ($LASTEXITCODE) { throw "Git failed: $args" }
}
function Restore-MenuPatch {
    if (!(Select-String -LiteralPath "$repo\$file" -SimpleMatch "'000.Scoop Apps'" -Quiet)) {
        Invoke-RepoGit apply --check $patch
        Invoke-RepoGit apply $patch
    }
    Invoke-RepoGit apply --reverse --check $patch
}
New-Item -Type Directory -Force -Path "$state\logs","$state\backup" | Out-Null
$lock = [IO.File]::Open("$state\maintenance.lock",'OpenOrCreate','ReadWrite','None')
try {
    Start-Transcript "$state\logs\up-$stamp.txt" | Out-Null
    try {
        if ($PatchOnly) { Restore-MenuPatch; return }
        if (!(Test-Path "$repo\.git")) { throw 'Initialize the Scoop Git checkout with scoop update first.' }
        $changes = Invoke-RepoGit status --porcelain --untracked-files=no
        if ($changes) {
            if (($changes -join '') -ne " M $file") { throw 'Review other Scoop changes before updating.' }
            Invoke-RepoGit diff --binary "--output=$state\backup\shortcuts-$stamp.patch" -- $file
            Invoke-RepoGit apply --reverse --check $patch
            Invoke-RepoGit apply --reverse $patch
        }
        try {
            Invoke-RepoGit diff --quiet -- $file
            & $cli update
            if ($LASTEXITCODE) { throw 'Core update failed' }
        } finally { Restore-MenuPatch }
        if ($CoreOnly) { return }
        for ($i=1; $i -le 5; $i++) {
            try { & $cli update '*'; $rc=$LASTEXITCODE } finally { Restore-MenuPatch }
            $lines = & $cli status
            $statusCode = $LASTEXITCODE
            $lines | Out-Host
            if (!$rc -and !$statusCode -and ($lines -match 'Everything is ok!') -and !($lines -match 'ERROR|WARN|failed|outdated|skipped')) {
                if (!$NoCleanup) {
                    & $cli cleanup '*'
                    if ($LASTEXITCODE) { throw 'Cleanup failed' }
                    & $cli cache rm '*'
                    if ($LASTEXITCODE) { throw 'Cache cleanup failed' }
                }
                return
            }
            if ($i -lt 5) { Start-Sleep 30 }
        }
        throw 'Update incomplete. Close running apps and retry. Cleanup skipped.'
    } finally { Stop-Transcript | Out-Null }
} finally { $lock.Dispose() }
