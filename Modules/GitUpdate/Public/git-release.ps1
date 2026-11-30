# Part of the GitUpdate module. See README.md one folder up or
# https://github.com/jasrasr/powershell/tree/main/Modules/GitUpdate
# for the module layout and release routine.

<#
.SYNOPSIS
Pushes the current WordPress project and creates its matching GitHub release tag.

.DESCRIPTION
Run this from the root of jl-wp-plugins-pack, jl-wp-theme-dark, or jl-wp-updater.
Reads the stable version from the project's main file and forms a v-prefixed tag.
After confirmation, runs git-update -Quick to commit and push all repository changes
to origin/main, verifies that main contains the release workflow, then creates and
pushes the matching annotated tag. The GitHub Actions workflow builds the ZIP and
publishes the release.

This command does not bump project versions. Update the version header (and the
JL_WP_PLUGINS_PACK_VERSION constant in the pack) and changelog first. It refuses
to reuse an existing local or remote tag.

.PARAMETER WhatIf
Preview the commit/push and release-tag operation without changing the repository.

.EXAMPLE
git-release -WhatIf
Show what would be committed and tagged from the current WordPress repository.

.EXAMPLE
git-release
After confirmation, commit/push the current repository and push its matching tag.

.LINK
https://github.com/jasrasr/powershell/tree/main/Modules/GitUpdate

.LINK
git-update

.NOTES
Filename : Public\git-release.ps1 (part of the GitUpdate module)
Revision : 1.0.0
Author   : Jason Lamb
Created  : 2026-11-30
Modified : 2026-11-30
Changelog:
  1.0.0 creates a version-matched release tag for the three JL WordPress repositories
#>
function git-release {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param()

    $projectDefinitions = @{
        'jl-wp-plugins-pack' = @{
            VersionFile = 'jl-wp-plugins-pack.php'
            GitHubRepo  = 'jasrasr/jl-wp-plugins-pack'
            Constant    = 'JL_WP_PLUGINS_PACK_VERSION'
        }
        'jl-wp-theme-dark' = @{
            VersionFile = 'style.css'
            GitHubRepo  = 'jasrasr/jl-wp-theme-dark'
            Constant    = $null
        }
        'jl-wp-updater' = @{
            VersionFile = 'jl-wp-updater.php'
            GitHubRepo  = 'jasrasr/jl-wp-updater'
            Constant    = $null
        }
    }

    $rootOutput = & git rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $rootOutput) {
        throw 'Run git-release from inside one of the three JL WordPress Git repositories.'
    }
    $repoRoot = [IO.Path]::GetFullPath(($rootOutput | Select-Object -First 1).Trim())
    $projectName = Split-Path -Leaf $repoRoot
    if (-not $projectDefinitions.ContainsKey($projectName)) {
        throw "Unsupported repository '$projectName'. Run this only in jl-wp-plugins-pack, jl-wp-theme-dark, or jl-wp-updater."
    }
    $project = $projectDefinitions[$projectName]

    $branch = (& git -C $repoRoot branch --show-current 2>$null | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0 -or $branch.Trim() -ne 'main') {
        throw "The current branch must be main; found '$branch'. Switch to main before releasing."
    }

    $origin = (& git -C $repoRoot remote get-url origin 2>$null | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0 -or -not $origin) {
        throw "Could not read the origin remote for '$projectName'."
    }
    $originMatch = [regex]::Match($origin.Trim(), '(?:github\.com[:/])(?<repository>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?$')
    if (-not $originMatch.Success -or $originMatch.Groups['repository'].Value -ne $project.GitHubRepo) {
        throw "The origin remote must point to https://github.com/$($project.GitHubRepo). Found '$($origin.Trim())'."
    }

    $versionPath = Join-Path $repoRoot $project.VersionFile
    if (-not (Test-Path -LiteralPath $versionPath -PathType Leaf)) {
        throw "Could not find the project version file '$($project.VersionFile)'."
    }
    $versionContents = Get-Content -LiteralPath $versionPath -Raw -ErrorAction Stop
    $versionMatch = [regex]::Match($versionContents, '(?m)^\s*\*\s*Version:\s*(?<version>\d+\.\d+\.\d+)\s*$')
    if (-not $versionMatch.Success) {
        throw "Could not read a stable x.y.z version from '$($project.VersionFile)'."
    }
    $version = $versionMatch.Groups['version'].Value

    if ($project.Constant) {
        $constantPattern = "(?m)^define\(\s*'$([regex]::Escape($project.Constant))'\s*,\s*'(?<version>\d+\.\d+\.\d+)'\s*\)\s*;"
        $constantMatch = [regex]::Match($versionContents, $constantPattern)
        if (-not $constantMatch.Success -or $constantMatch.Groups['version'].Value -ne $version) {
            throw "The $($project.Constant) constant must match the plugin Version header ($version)."
        }
    }

    $tag = "v$version"
    $localTags = @(& git -C $repoRoot tag --list $tag)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not inspect local Git tags.'
    }
    if ($localTags.Count -gt 0) {
        throw "Tag '$tag' already exists locally. Bump the project version before releasing again."
    }

    $remoteTags = @(& git -C $repoRoot ls-remote --tags --refs origin "refs/tags/$tag" 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw "Could not check GitHub for tag '$tag'. Check network access and try again."
    }
    if ($remoteTags.Count -gt 0) {
        throw "Tag '$tag' already exists on GitHub. Bump the project version before releasing again."
    }

    $pendingChanges = @(& git -C $repoRoot status --short)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not inspect the repository status.'
    }

    Write-Host "Repository: $projectName"
    Write-Host "Project version: $version"
    Write-Host "Release tag: $tag"
    Write-Host 'Pending changes (git-update -Quick stages and commits all of these):'
    if ($pendingChanges.Count -gt 0) {
        $pendingChanges | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host '  none'
    }

    $action = 'Run git-update -Quick, push main, then create and push the GitHub release tag'
    if (-not $PSCmdlet.ShouldProcess("$projectName ($tag)", $action)) {
        return
    }
    if (-not (Get-Command -Name git-update -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'The git-update function is not loaded. Reload the GitUpdate module, then run git-release again.'
    }

    Push-Location -LiteralPath $repoRoot
    try {
        git-update -Quick
    } finally {
        Pop-Location
    }

    $remainingChanges = @(& git -C $repoRoot status --porcelain)
    if ($LASTEXITCODE -ne 0 -or $remainingChanges.Count -gt 0) {
        throw 'git-update did not leave a clean working tree. Resolve the reported Git issue before tagging.'
    }

    & git -C $repoRoot fetch origin main --tags
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not fetch origin/main and tags after pushing. No release tag was created.'
    }
    $head = (& git -C $repoRoot rev-parse HEAD 2>$null | Select-Object -First 1)
    $remoteMain = (& git -C $repoRoot rev-parse refs/remotes/origin/main 2>$null | Select-Object -First 1)
    if ($LASTEXITCODE -ne 0 -or $head.Trim() -ne $remoteMain.Trim()) {
        throw 'Local HEAD is not the current origin/main commit. No release tag was created.'
    }

    & git -C $repoRoot cat-file -e 'origin/main:.github/workflows/release.yml' 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'The release workflow is not on origin/main yet. Push the workflow before releasing.'
    }

    $committedContents = (& git -C $repoRoot show "HEAD:$($project.VersionFile)" 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not read the committed project version.'
    }
    $committedVersionMatch = [regex]::Match($committedContents, '(?m)^\s*\*\s*Version:\s*(?<version>\d+\.\d+\.\d+)\s*$')
    if (-not $committedVersionMatch.Success -or $committedVersionMatch.Groups['version'].Value -ne $version) {
        throw "The committed version does not match the version read at release start ($version). No tag was created."
    }

    if ($project.Constant) {
        $committedConstantPattern = "(?m)^define\(\s*'$([regex]::Escape($project.Constant))'\s*,\s*'(?<version>\d+\.\d+\.\d+)'\s*\)\s*;"
        $committedConstantMatch = [regex]::Match($committedContents, $committedConstantPattern)
        if (-not $committedConstantMatch.Success -or $committedConstantMatch.Groups['version'].Value -ne $version) {
            throw "The committed $($project.Constant) constant does not match the header. No tag was created."
        }
    }

    $localTags = @(& git -C $repoRoot tag --list $tag)
    if ($LASTEXITCODE -ne 0 -or $localTags.Count -gt 0) {
        throw "Tag '$tag' now exists locally. No tag was changed."
    }
    $remoteTags = @(& git -C $repoRoot ls-remote --tags --refs origin "refs/tags/$tag" 2>$null)
    if ($LASTEXITCODE -ne 0 -or $remoteTags.Count -gt 0) {
        throw "Tag '$tag' now exists remotely or GitHub could not be checked. No tag was created."
    }

    & git -C $repoRoot tag -a $tag -m "Release $version"
    if ($LASTEXITCODE -ne 0) {
        throw "Could not create tag '$tag'."
    }
    & git -C $repoRoot push origin $tag
    if ($LASTEXITCODE -ne 0) {
        throw "Tag '$tag' exists locally but could not be pushed. Check GitHub before retrying."
    }

    Write-Host "Pushed $tag. GitHub Actions will build and publish the release." -ForegroundColor Green
}
