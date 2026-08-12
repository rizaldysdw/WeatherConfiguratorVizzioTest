<#
.SYNOPSIS
    Detects and repairs Git LFS pointer stubs in an Unreal Engine project.

.DESCRIPTION
    When a repository is checked out without Git LFS's smudge filter running,
    binary assets (.uasset / .umap / textures) are left on disk as ~130 byte
    text pointer files. Unreal cannot parse these, so the editor opens with an
    empty Content Browser and the level loads with missing actors.

    This script:
      1. Verifies git and git-lfs are available.
      2. Warns if the Unreal Editor currently has the project open.
      3. Ensures the LFS filters are configured for this repository.
      4. Scans every LFS-tracked file for the pointer signature.
      5. Restores real content from the local LFS cache (offline), then falls
         back to fetching from the remote for anything still missing.
      6. Re-scans to prove the repair worked, and verifies cache integrity.

    Safe to run at any time. If nothing is stubbed it reports and exits without
    touching the working tree.

.PARAMETER RepoRoot
    Path inside the repository. Defaults to the location of this script, which
    resolves the repository root correctly from anywhere in the working tree.

.PARAMETER SkipFetch
    Repair only from the local LFS cache. Never contacts the remote. Use when
    offline or when you want a guaranteed fast run.

.PARAMETER Force
    Proceed even if the Unreal Editor appears to be running.

.EXAMPLE
    .\Fix-UnrealLfsAssets.ps1
    Scan and repair using the local cache, fetching anything missing.

.EXAMPLE
    .\Fix-UnrealLfsAssets.ps1 -SkipFetch
    Offline repair only.

.NOTES
    Exit codes: 0 = healthy or repaired, 1 = prerequisite/environment problem,
    2 = some files could not be restored.
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [string] $RepoRoot,
    [switch] $SkipFetch,
    [switch] $Force
)

Set-StrictMode -Version Latest

# Every valid LFS pointer file begins with this exact line.
$script:PointerPrefix = 'version https://git-lfs.github.com/spec/v1'

# Pointer files are tiny by definition; this bounds the work when scanning
# thousands of multi-megabyte assets.
$script:MaxPointerBytes = 1024

function Write-Step { param([string]$Message) Write-Host ''; Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Good { param([string]$Message) Write-Host "    $Message" -ForegroundColor Green }
function Write-Note { param([string]$Message) Write-Host "    $Message" -ForegroundColor Gray }
function Write-Warn { param([string]$Message) Write-Host "    $Message" -ForegroundColor Yellow }
function Write-Fail { param([string]$Message) Write-Host "    $Message" -ForegroundColor Red }

function Invoke-Git {
    <#  Runs git in the repo and returns its stdout+stderr lines.
        Sets $script:GitExitCode rather than throwing, because git uses exit
        codes for ordinary outcomes (e.g. 1 for "no matches"). #>
    param([Parameter(Mandatory)][string[]] $Arguments)

    $output = & git @Arguments 2>&1
    $script:GitExitCode = $LASTEXITCODE
    return $output
}

function Test-IsLfsPointer {
    param([Parameter(Mandatory)][string] $Path)

    try {
        $info = New-Object System.IO.FileInfo $Path
        if (-not $info.Exists) { return $false }
        if ($info.Length -eq 0 -or $info.Length -gt $script:MaxPointerBytes) { return $false }

        $count  = [int][Math]::Min($info.Length, 64)
        $buffer = New-Object byte[] $count
        $stream = [System.IO.File]::OpenRead($Path)
        try { $null = $stream.Read($buffer, 0, $count) } finally { $stream.Dispose() }

        return [System.Text.Encoding]::ASCII.GetString($buffer).StartsWith($script:PointerPrefix)
    }
    catch {
        # Unreadable (locked, permissions) is not the same as stubbed.
        return $false
    }
}

function Get-StubbedFiles {
    param(
        [Parameter(Mandatory)][string]   $Root,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $RelativePaths
    )

    $stubs = New-Object System.Collections.Generic.List[string]
    foreach ($relative in $RelativePaths) {
        if ([string]::IsNullOrWhiteSpace($relative)) { continue }
        $full = Join-Path $Root ($relative -replace '/', '\')
        if (Test-IsLfsPointer -Path $full) { $stubs.Add($relative) | Out-Null }
    }

    # The unary comma stops PowerShell unrolling the list on return. Without it
    # an empty list becomes $null, and .Count then throws under StrictMode.
    return ,$stubs
}

function Show-StubSample {
    param(
        [Parameter(Mandatory)][System.Collections.Generic.List[string]] $Stubs,
        [int] $Limit = 8
    )

    foreach ($relative in ($Stubs | Select-Object -First $Limit)) {
        Write-Note "  - $relative"
    }
    if ($Stubs.Count -gt $Limit) {
        Write-Note "  ... and $($Stubs.Count - $Limit) more"
    }
}

# ---------------------------------------------------------------------------
# 1. Prerequisites
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Unreal Engine - Git LFS asset repair' -ForegroundColor White
Write-Host '------------------------------------' -ForegroundColor DarkGray

Write-Step 'Checking prerequisites'

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Fail 'git was not found on PATH. Install Git for Windows: https://git-scm.com/download/win'
    exit 1
}
Write-Good "git found: $((& git --version) -join '')"

$lfsVersion = Invoke-Git @('lfs', 'version')
if ($script:GitExitCode -ne 0) {
    Write-Fail 'git-lfs is not installed. This is almost certainly the original cause of the problem.'
    Write-Note 'Install it from https://git-lfs.com/ (or: winget install GitHub.GitLFS), then re-run this script.'
    exit 1
}
Write-Good "git-lfs found: $($lfsVersion -join '')"

# ---------------------------------------------------------------------------
# 2. Locate the repository
# ---------------------------------------------------------------------------

Write-Step 'Locating repository'

$searchFrom = if ($RepoRoot)      { $RepoRoot }
              elseif ($PSScriptRoot) { $PSScriptRoot }
              else                 { (Get-Location).Path }

if (-not (Test-Path -LiteralPath $searchFrom)) {
    Write-Fail "Path does not exist: $searchFrom"
    exit 1
}

Push-Location -LiteralPath $searchFrom
try {
    $topLevel = Invoke-Git @('rev-parse', '--show-toplevel')
    if ($script:GitExitCode -ne 0) {
        Write-Fail "Not inside a Git repository: $searchFrom"
        Write-Note 'Pass -RepoRoot with a path inside the project repository.'
        exit 1
    }
}
finally { Pop-Location }

$repo = (Resolve-Path -LiteralPath ($topLevel | Select-Object -First 1)).Path
Write-Good "Repository: $repo"

Set-Location -LiteralPath $repo

$project = Get-ChildItem -LiteralPath $repo -Filter '*.uproject' -File -ErrorAction SilentlyContinue |
           Select-Object -First 1
if ($project) {
    Write-Good "Unreal project: $($project.Name)"
} else {
    Write-Warn 'No .uproject found at the repository root. Continuing anyway.'
}

# ---------------------------------------------------------------------------
# 3. Sanity-check LFS tracking configuration
# ---------------------------------------------------------------------------

Write-Step 'Verifying LFS configuration'

$attributesPath = Join-Path $repo '.gitattributes'
if (Test-Path -LiteralPath $attributesPath) {
    $lfsRules = @(Get-Content -LiteralPath $attributesPath |
                  Where-Object { $_ -match 'filter\s*=\s*lfs' })
    if ($lfsRules.Count -gt 0) {
        Write-Good "$($lfsRules.Count) LFS tracking rule(s) in .gitattributes"
    } else {
        Write-Warn '.gitattributes exists but declares no LFS filters. New binary assets will be committed to plain Git.'
    }
} else {
    Write-Warn 'No .gitattributes found. Binary assets are not being tracked by LFS.'
    Write-Note 'Suggested: git lfs track "*.uasset" "*.umap" "*.fbx" "*.png"'
}

# ---------------------------------------------------------------------------
# 4. Scan (read-only: safe to run with the editor open)
# ---------------------------------------------------------------------------

Write-Step 'Scanning LFS-tracked files for pointer stubs'

# core.quotepath=false keeps non-ASCII paths usable rather than \nnn escaped.
$tracked = @(Invoke-Git @('-c', 'core.quotepath=false', 'lfs', 'ls-files', '--name-only'))
if ($script:GitExitCode -ne 0) {
    Write-Fail 'Could not list LFS-tracked files.'
    $tracked | ForEach-Object { Write-Note $_ }
    exit 1
}

$tracked = @($tracked | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($tracked.Count -eq 0) {
    Write-Warn 'This repository tracks no files in LFS. Nothing to repair.'
    exit 0
}
Write-Good "$($tracked.Count) tracked file(s) to check"

$stubs = Get-StubbedFiles -Root $repo -RelativePaths $tracked

if ($stubs.Count -eq 0) {
    Write-Good 'No pointer stubs found. All assets hold real content.'
    Write-Host ''
    Write-Host 'Project is healthy. Nothing to do.' -ForegroundColor Green
    Write-Host ''
    exit 0
}

Write-Warn "$($stubs.Count) of $($tracked.Count) tracked file(s) are pointer stubs:"
Show-StubSample -Stubs $stubs

# ---------------------------------------------------------------------------
# 5. Pre-repair guards
# ---------------------------------------------------------------------------

# Only enforced once we know a repair is actually needed, so that a routine
# health check stays usable while working in the editor.
$editors = @(Get-Process -Name 'UnrealEditor', 'UnrealEditor-Win64-DebugGame', 'UE4Editor' -ErrorAction SilentlyContinue)
if ($editors.Count -gt 0) {
    Write-Step 'Unreal Editor is running'
    Write-Warn "Detected $($editors.Count) running editor process(es)."
    Write-Note 'Rewriting assets underneath a live editor risks stale or locked files.'
    if (-not $Force) {
        Write-Fail 'Close the Unreal Editor and re-run, or pass -Force to override.'
        exit 1
    }
    Write-Warn 'Continuing because -Force was supplied.'
}

# Idempotent: installs the smudge/clean filters and hooks for this repo only,
# leaving the machine-wide configuration untouched. Without this, a later
# checkout can silently reintroduce the same pointer stubs.
$null = Invoke-Git @('lfs', 'install', '--local')
if ($script:GitExitCode -ne 0) {
    Write-Warn 'Could not configure LFS filters for this repository. Attempting repair regardless.'
} else {
    Write-Good 'LFS filters configured for this repository'
}

# ---------------------------------------------------------------------------
# 6. Repair - local cache first, then remote
# ---------------------------------------------------------------------------

Write-Step 'Restoring from local LFS cache'
Write-Note 'Running: git lfs checkout'

$checkout = Invoke-Git @('lfs', 'checkout')
if ($script:GitExitCode -ne 0) {
    Write-Warn 'git lfs checkout reported a problem:'
    $checkout | ForEach-Object { Write-Note $_ }
} else {
    Write-Good 'Local restore complete'
}

$stubs = Get-StubbedFiles -Root $repo -RelativePaths $tracked

if ($stubs.Count -gt 0 -and -not $SkipFetch) {
    Write-Step 'Fetching missing objects from remote'
    Write-Warn "$($stubs.Count) file(s) were not in the local cache. Downloading (this may take a while)."
    Write-Note 'Running: git lfs pull'

    $pull = Invoke-Git @('lfs', 'pull')
    if ($script:GitExitCode -ne 0) {
        Write-Warn 'git lfs pull reported a problem:'
        $pull | ForEach-Object { Write-Note $_ }
    } else {
        Write-Good 'Remote fetch complete'
    }

    $stubs = Get-StubbedFiles -Root $repo -RelativePaths $tracked
}
elseif ($stubs.Count -gt 0 -and $SkipFetch) {
    Write-Note 'Skipping remote fetch because -SkipFetch was supplied.'
}

# ---------------------------------------------------------------------------
# 7. Verify
# ---------------------------------------------------------------------------

Write-Step 'Verifying result'

if ($stubs.Count -gt 0) {
    Write-Fail "$($stubs.Count) file(s) could not be restored:"
    Show-StubSample -Stubs $stubs -Limit 20
    Write-Host ''
    Write-Note 'These objects are missing from both the local cache and the remote.'
    Write-Note 'Likely causes: the objects were never pushed (git lfs push --all origin),'
    Write-Note 'the remote is out of LFS storage quota, or you lack access to it.'
    Write-Host ''
    exit 2
}

Write-Good 'All tracked files now hold real content'

$fsck = Invoke-Git @('lfs', 'fsck')
if ($script:GitExitCode -eq 0) {
    Write-Good 'LFS integrity check passed'
} else {
    Write-Warn 'LFS integrity check reported issues:'
    $fsck | Select-Object -Last 10 | ForEach-Object { Write-Note $_ }
}

Write-Host ''
Write-Host 'Repair complete. Reopen the project in Unreal Engine.' -ForegroundColor Green
Write-Note 'Expect a one-time shader compile on first load while the cache rebuilds.'
Write-Host ''
exit 0
