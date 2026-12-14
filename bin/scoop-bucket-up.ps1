# Read-only unless -Apply is specified. Never publish pre-existing local commits.
[CmdletBinding()]
param([switch]$Apply,[switch]$Commit,[switch]$Push,[string]$App='*')
$ErrorActionPreference='Stop'
if ($Push -and !$Commit) { throw 'Use -Apply -Commit -Push together' }
if ($Commit -and !$Apply) { throw 'Commit requires -Apply' }
if ($App -ne '*' -and $App -notmatch '^[a-zA-Z0-9_-]+$') { throw 'Invalid app name' }
$root=Split-Path (Split-Path (Get-Command scoop.ps1 -CommandType ExternalScript).Source)
$state=Join-Path $root 'persist\scoop-tools'
$repo=Join-Path $root 'buckets\niaojin'
$checker=Join-Path $root 'apps\scoop\current\bin\checkver.ps1'
$pwsh=Join-Path $root 'apps\pwsh\current\pwsh.exe'
function Invoke-RepoGit {
    $v=& git -C $repo @args
    if ($LASTEXITCODE) { throw "Git error: $args" }
    $v
}
function Confirm-Origin {
    $urls=@(Invoke-RepoGit remote get-url --all origin)
    $urls+=@(Invoke-RepoGit remote get-url --push --all origin)
    if ($urls.Count -ne 2) { throw 'Expected one origin and one push URL' }
    foreach ($url in $urls) {
        if ($url -notmatch '^(https://github\.com/|git@github\.com:)niaojin0407/scoop-niaojin(\.git)?$') { throw 'Unexpected origin' }
    }
    if ((Invoke-RepoGit branch --show-current) -ne 'main') { throw 'Expected main' }
}
$stamp=Get-Date -Format yyyyMMdd-HHmmss-fff
New-Item -Type Directory -Force -Path "$state\logs","$state\backup" | Out-Null
$lock=[IO.File]::Open("$state\maintenance.lock",'OpenOrCreate','ReadWrite','None')
try {
    Start-Transcript "$state\logs\bucket-$stamp.txt" | Out-Null
    try {
        Confirm-Origin
        $head=Invoke-RepoGit rev-parse HEAD
        if ($Apply -and (Invoke-RepoGit status --porcelain)) { throw 'Working tree not clean' }
        if ($Commit) {
            foreach ($key in 'user.name','user.email') {
                if (!(Invoke-RepoGit config --get $key)) { throw 'Configure Git identity first' }
            }
        }
        if ($Push) {
            Invoke-RepoGit fetch origin main
            if ((Invoke-RepoGit rev-parse FETCH_HEAD) -ne $head) { throw 'Local and remote history differ' }
        }
        $files=@(Get-ChildItem -LiteralPath $repo -File -Filter '*.json' | Where-Object BaseName -like $App)
        if (!$files.Count) { throw 'No matching manifests' }
        $stage=New-Item -ItemType Directory -Path "$state\backup\bucket-$stamp"
        $changed=@(); $failed=@()
        foreach ($file in $files) {
            $name=$file.BaseName
            if ($name -notmatch '^[a-zA-Z0-9_-]+$') { throw 'Unexpected filename' }
            $old=Get-Content $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if (!$old.checkver) { Write-Host "SKIP $name (manual release)"; continue }
            $copy=Join-Path $stage.FullName $file.Name
            Copy-Item -LiteralPath $file.FullName -Destination $copy
            $before=(Get-FileHash $copy).Hash
            $opts=@('-NoProfile','-File',$checker,'-Dir',$stage.FullName,'-App',$name)
            if ($Apply -and $old.autoupdate) { $opts+='-Update' }
            $output=& $pwsh @opts 2>&1
            $rc=$LASTEXITCODE
            $output | Out-Host
            if ($rc -or !$output -or ($output -match 'failed|error|couldn.t|can.t|could not|unable to|not found|no match|exception|timed out|invalid')) { $failed+=$name; continue }
            if (!$Apply -or (Get-FileHash $copy).Hash -eq $before) { continue }
            $new=Get-Content $copy -Raw -Encoding UTF8 | ConvertFrom-Json
            if (!$new.version -or $new.version -eq $old.version -or !($new.hash -or $new.architecture.'64bit'.hash -or $new.architecture.'32bit'.hash)) { $failed+=$name; continue }
            $changed+=$file.Name
        }
        if ($failed.Count) { throw "Check failed: $failed. No changes applied. Retry with -App NAME." }
        if (!$changed.Count) { Write-Host 'No files written to bucket'; return }
        Confirm-Origin
        if ((Invoke-RepoGit status --porcelain) -or (Invoke-RepoGit rev-parse HEAD) -ne $head) { throw 'Repository changed during checks' }
        foreach ($f in $changed) { Copy-Item -LiteralPath (Join-Path $stage.FullName $f) -Destination (Join-Path $repo $f) }
        Invoke-RepoGit diff --stat -- $changed
        if ($Commit) {
            Invoke-RepoGit commit --only -m "Update: $changed" -- $changed
            if ($Push) { Confirm-Origin; Invoke-RepoGit push origin HEAD:refs/heads/main }
        }
    } finally { Stop-Transcript | Out-Null }
} finally { $lock.Dispose() }
