# Part of the GitUpdate module. See README.md one folder up (..\README.md, or
# https://github.com/jasrasr/powershell/blob/main/Modules/GitUpdate/README.md)
# for the layout, usage, and release routine.

<#
.SYNOPSIS
Smart git pull/add/commit/push for the current repository.

.DESCRIPTION
Pulls with rebase and autostash, stages all changes, generates a commit message,
commits, and pushes to origin/main. The commit message is generated from the staged
diff via OpenAI (gpt-4o-mini). If the key is missing, the API call fails, or -Quick is
used, a timestamped message is used instead. Stops without committing or pushing if the
pull fails. Requires the current branch to be main. Warns and skips the update
when a different branch is checked out, HEAD is detached, or the branch cannot
be determined. Initialized and newly discovered submodules are processed by default,
children before their parent is committed. A failed child prevents the parent push.
A detached submodule may be attached to main only when its checked-out commit and
working changes can be preserved; otherwise the update stops for manual resolution.

The OpenAI key comes from the GIT_UPDATE_OPENAI_API_KEY environment variable. If that is
not set and the Bitwarden CLI (bw) is installed and already unlocked in the current
session (BW_SESSION set), the key is read from the Bitwarden item named by
GIT_UPDATE_BW_ITEM (default 'OpenAI - git-update'). The function never unlocks Bitwarden,
never prompts for a password, and never prints the key.

After an AI-generated message, shows the model OpenAI reports it used and the prompt,
completion, and total token counts for the call.

.PARAMETER Quick
Skip AI and use a timestamped commit message.

.EXAMPLE
git-update
Run from inside a git repository to pull, commit with an AI-generated message, and push.

.EXAMPLE
git-update -Quick
Same, but use a timestamped commit message instead of calling OpenAI.

.LINK
https://github.com/jasrasr/powershell/tree/main/Modules/GitUpdate

.LINK
git-update-all

.LINK
https://platform.openai.com/docs/api-reference/chat

.NOTES
Filename : Public\git-update.ps1 (part of the GitUpdate module)
Revision : 1.5.0
Author   : Jason Lamb (with help from Claude Code CLI)
Created  : 2026-05-05
Modified : 2026-12-22
Changelog:
  1.5.0 allows invocation from a subfolder of a Git repository and restores the
        caller's original location after the update
  1.4.0 detects submodules, safely attaches detached checkouts, updates children before parents,
        retries unpublished commits and aggregates AI usage across the repository tree
  1.3.0 warns and skips before pulling when the current branch is not main
  1.0.0 initial release
  1.0.1 bail out on pull failure instead of committing/pushing into a diverged state;
        switched pull to --rebase --autostash; added push-failure handling
  1.0.2 set GIT_ASK_YESNO=false so Git for Windows no longer prompts "Should I try
        again? (y/n)" when it can't delete a stale ref/object directory (usually
        because OneDrive or antivirus is briefly holding a lock on it)
  1.0.3 push explicitly to origin/main
  1.0.4 suppress CRLF-to-LF warnings on git add (core.safecrlf=false for that call only)
  1.0.5 converted header and usage examples to comment-based help (Get-Help git-update);
        copied unchanged into the GitUpdate module
  1.0.6 added .LINK entries (repository, git-update-all, OpenAI chat API) to the help
  1.0.7 first .LINK now points to the GitUpdate module folder on GitHub (used by Get-Help -Online)
  1.1.0 shows the model and token usage (prompt/completion/total) reported by OpenAI after an
        AI-generated message; stores them in $script:GitUpdateLastAiUsage so git-update-all
        can total them
  1.1.1 added a comment at the top linking back to the module README (no code change)
  1.2.0 optional Bitwarden fallback for the OpenAI key: if GIT_UPDATE_OPENAI_API_KEY is not
        set and bw is installed with BW_SESSION set, reads the key with `bw get password`
        (item from GIT_UPDATE_BW_ITEM, default 'OpenAI - git-update') into a local variable;
        never unlocks the vault or prompts; falls back to a timestamped message if unavailable
#>
function git-update {
    param(
        [switch]$Quick
    )

    # One invocation owns the usage and success state, including all descendants.
    $script:GitUpdateLastAiUsage = @()
    $script:GitUpdateLastSucceeded = $false

    function Invoke-GitUpdateRepository {
        param([string]$ExpectedPin)

        $repositoryPath = (Get-Location).Path
        $root = git rev-parse --show-toplevel
        if ($LASTEXITCODE -ne 0 -or -not $root -or
            [IO.Path]::GetFullPath($root) -ne [IO.Path]::GetFullPath($repositoryPath)) {
            throw "Navigate to a Git repository root first: '$repositoryPath'."
        }
        $gitDir = git rev-parse --absolute-git-dir
        if ($LASTEXITCODE -ne 0) { throw "Cannot resolve Git metadata for '$repositoryPath'." }

        $branch = git branch --show-current
        if ($LASTEXITCODE -ne 0) { throw "Cannot determine branch for '$repositoryPath'." }
        if ($branch -cne 'main') {
            $branchLabel = if ($branch) { "branch '$branch'" } else { 'a detached HEAD' }
            throw "Skipping '$repositoryPath' because it has $branchLabel. Switch to 'main' to use git-update."
        }

        $datetime = Get-Date -Format 'yyyy-MM-dd HH:mm'

        # Git for Windows' mingw compat layer will interactively prompt
        # "Deletion of directory 'X' failed. Should I try again? (y/n)" when it can't
        # rmdir a stale ref/loose-object directory (common on OneDrive-synced repos,
        # where OneDrive briefly locks files it's indexing/uploading). Setting
        # GIT_ASK_YESNO to a command that always fails ("false") makes git treat every
        # such prompt as an automatic "no" instead of blocking on stdin.
        $env:GIT_ASK_YESNO = 'false'

        # Pull latest (rebase + autostash so uncommitted local changes don't block the pull)
        Write-Host "Pulling latest changes..." -ForegroundColor Cyan
        git pull --rebase --autostash --no-recurse-submodules origin main
        if ($LASTEXITCODE -ne 0) {
            Write-Host "Pull failed. Refusing to commit/push into a diverged state." -ForegroundColor Red
            if (Test-Path (Join-Path $gitDir 'rebase-merge')) {
                Write-Host "Aborting in-progress rebase..." -ForegroundColor Yellow
                git rebase --abort
            }
            Write-Host "Resolve manually (git status), then run git-update again." -ForegroundColor Yellow
            throw "Pull failed for '$repositoryPath'."
        }

        # Read the parent index (mode 160000 = gitlink), not arbitrary nested repositories.
        if ($ExpectedPin) {
            git merge-base --is-ancestor $ExpectedPin HEAD
            if ($LASTEXITCODE -ne 0) { throw "Submodule '$repositoryPath' does not contain the parent's pinned commit. Resolve manually." }
        }
        $entries = @(git -c core.quotePath=false ls-files --stage)
        if ($LASTEXITCODE -ne 0) { throw "Cannot enumerate submodules in '$repositoryPath'." }
        foreach ($entry in $entries) {
            if ($entry -notmatch '^160000 ') { continue }
            if ($entry -notmatch '^160000 ([0-9a-f]+) 0\t(.+)$') {
                throw "Unmerged or invalid submodule index entry in '$repositoryPath'."
            }
            $pin = $Matches[1]
            $path = $Matches[2]
            if ($path.StartsWith('"')) { throw "Quoted submodule paths require manual handling: $path" }
            $child = Join-Path $repositoryPath $path
            $modulePaths = @(git config --file .gitmodules --get-regexp '^submodule\..*\.path$')
            if ($LASTEXITCODE -ne 0) { throw "Cannot read .gitmodules in '$repositoryPath'." }
            $moduleKey = $null
            foreach ($modulePath in $modulePaths) {
                if ($modulePath -match '^(submodule\..+\.path)\s+(.+)$' -and $Matches[2] -ceq $path) {
                    $moduleKey = $Matches[1]
                    break
                }
            }
            if (-not $moduleKey) { throw "No .gitmodules entry for '$path'." }
            $branchKey = $moduleKey.Substring(0, $moduleKey.Length - 5) + '.branch'
            $configuredBranch = git config --file .gitmodules --get $branchKey
            if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 1) { throw "Cannot read branch configuration for '$path'." }
            if ($configuredBranch -and $configuredBranch -cne 'main' -and $configuredBranch -ne '.') {
                throw "Submodule '$child' is configured for '$configuredBranch', not main. Resolve manually."
            }
            Write-Host "Submodule: $child" -ForegroundColor Magenta

            if (-not (Test-Path -LiteralPath (Join-Path $child '.git'))) {
                git submodule update --init -- $path
                if ($LASTEXITCODE -ne 0) { throw "Cannot initialize submodule '$child'." }
            }

            Push-Location -LiteralPath $child
            try {
                $childRoot = git rev-parse --show-toplevel
                if ($LASTEXITCODE -ne 0 -or -not $childRoot -or
                    [IO.Path]::GetFullPath($childRoot) -ne [IO.Path]::GetFullPath($child)) {
                    throw "Invalid submodule working tree '$child'."
                }
                $childBranch = git branch --show-current
                if ($LASTEXITCODE -ne 0) { throw "Cannot determine submodule branch '$child'." }
                if (-not $childBranch) {
                    $head = git rev-parse HEAD
                    if ($LASTEXITCODE -ne 0) { throw "Cannot read detached HEAD in '$child'." }
                    $dirty = @(git status --porcelain --ignore-submodules=none)
                    if ($LASTEXITCODE -ne 0) { throw "Cannot check submodule status '$child'." }
                    # Never abandon a detached commit or move edits onto a different commit.
                    git fetch origin main
                    if ($LASTEXITCODE -ne 0) { throw "Cannot fetch origin/main in '$child'." }
                    if ($head -ne $pin) {
                        git merge-base --is-ancestor $head $pin
                        if ($LASTEXITCODE -ne 0 -or $dirty.Count -gt 0) {
                            throw "Detached submodule '$child' has changes or commits outside the pinned history. Preserve them manually and switch to main."
                        }
                    }
                    $localMain = git branch --list main
                    if ($LASTEXITCODE -ne 0) { throw "Cannot inspect local main in '$child'." }
                    $targetRef = if ($localMain) { 'refs/heads/main' } else { 'refs/remotes/origin/main' }
                    $target = git rev-parse --verify $targetRef
                    if ($LASTEXITCODE -ne 0) { throw "Cannot resolve main in '$child'." }
                    git merge-base --is-ancestor $head $target
                    $headContained = $LASTEXITCODE -eq 0
                    if (-not $headContained) {
                        git merge-base --is-ancestor $target $head
                        if ($LASTEXITCODE -ne 0 -or -not $localMain) {
                            throw "main does not contain detached HEAD in '$child'. Resolve manually."
                        }
                        # main is strictly behind the current pinned HEAD. Advance only its ref
                        # (no worktree change), then attach HEAD without disturbing local edits.
                        git branch -f main $head
                        if ($LASTEXITCODE -ne 0) { throw "Cannot advance main in '$child'." }
                        $target = $head
                    }
                    if ($dirty.Count -gt 0 -and $target -ne $head) {
                        throw "Detached submodule '$child' has edits and main points elsewhere. Switch manually without losing changes."
                    }
                    if ($localMain) {
                        git switch --no-recurse-submodules main
                    } else {
                        git switch --no-recurse-submodules -c main --track origin/main
                    }
                    if ($LASTEXITCODE -ne 0) { throw "Cannot switch submodule '$child' to main." }
                }
                Invoke-GitUpdateRepository -ExpectedPin $pin
                $remaining = @(git status --porcelain --ignore-submodules=none)
                if ($LASTEXITCODE -ne 0 -or $remaining.Count -gt 0) {
                    throw "Submodule '$child' is not clean after update. Refusing to publish the parent."
                }
            }
            finally {
                Pop-Location
            }
        }

        $unmerged = @(git ls-files --unmerged)
        if ($LASTEXITCODE -ne 0 -or $unmerged.Count -gt 0) {
            throw "Unresolved merge entries in '$repositoryPath'. Resolve manually."
        }

        # Stage all changes
        Write-Host "Staging all changes..." -ForegroundColor Cyan
        # core.safecrlf=false hides the "CRLF will be replaced by LF" warning for working
        # files that are still CRLF on disk; .gitattributes already stores them as LF.
        git -c core.safecrlf=false add -A
        if ($LASTEXITCODE -ne 0) { throw "Staging failed for '$repositoryPath'." }

        # Check if anything is staged
        git diff --cached --quiet
        $diffExit = $LASTEXITCODE
        if ($diffExit -ne 0 -and $diffExit -ne 1) { throw "Cannot inspect staged changes in '$repositoryPath'." }
        if ($diffExit -eq 1) {

            # Determine commit message
            if ($Quick) {
                $commitMessage = "updated several files $datetime"
                Write-Host "Quick mode: using timestamped message." -ForegroundColor Cyan
            } else {
                # API key: environment variable first, then Bitwarden if the CLI is installed and already
                # unlocked (BW_SESSION set). The key is held only in a local variable and never printed.
                $apiKey = $env:GIT_UPDATE_OPENAI_API_KEY
                if (-not $apiKey -and $env:BW_SESSION -and (Get-Command bw -CommandType Application -ErrorAction SilentlyContinue)) {
                    $bwItem = if ($env:GIT_UPDATE_BW_ITEM) { $env:GIT_UPDATE_BW_ITEM } else { 'OpenAI - git-update' }
                    $bwOutput = & bw get password $bwItem --nointeraction 2>$null
                    if ($LASTEXITCODE -eq 0 -and $bwOutput) {
                        $apiKey = ($bwOutput | Select-Object -First 1).ToString().Trim()
                        Write-Host "Using OpenAI key from Bitwarden item '$bwItem'." -ForegroundColor DarkGray
                    } else {
                        Write-Host "Bitwarden lookup failed (vault locked, or item '$bwItem' not found)." -ForegroundColor Yellow
                    }
                    $bwOutput = $null
                }

                if (-not $apiKey) {
                    Write-Host "No OpenAI API key available (GIT_UPDATE_OPENAI_API_KEY not set, Bitwarden not unlocked). Falling back to timestamped message." -ForegroundColor Yellow
                    $commitMessage = "updated several files $datetime"
                } else {
                    Write-Host "Generating AI commit message from diff..." -ForegroundColor Cyan

                    $diff = git diff --cached
                    $diffText = $diff -join "`n"

                    # Truncate if too large
                    if ($diffText.Length -gt 4000) {
                        $diffText = $diffText.Substring(0, 4000) + "`n[diff truncated]"
                    }

                    $body = @{
                        model    = "gpt-4o-mini"
                        messages = @(
                            @{
                                role    = "system"
                                content = "You are a git commit message generator. Given a git diff, write a concise, meaningful commit message in present tense, under 72 characters. Return only the commit message, no explanation. Do not mention AI, artificial intelligence, or automation in the message."
                            },
                            @{
                                role    = "user"
                                content = $diffText
                            }
                        )
                    } | ConvertTo-Json -Depth 6

                    try {
                        $response = Invoke-RestMethod `
                            -Uri "https://api.openai.com/v1/chat/completions" `
                            -Headers @{ Authorization = "Bearer $apiKey" } `
                            -Method Post `
                            -ContentType "application/json" `
                            -Body $body

                        $commitMessage = $response.choices[0].message.content.Trim()
                        Write-Host "AI message: $commitMessage" -ForegroundColor Green

                        # Model and token usage as reported by OpenAI
                        $usage = $response.usage
                        if ($usage) {
                            $script:GitUpdateLastAiUsage += [pscustomobject]@{
                                Model            = $response.model
                                PromptTokens     = [int]$usage.prompt_tokens
                                CompletionTokens = [int]$usage.completion_tokens
                                TotalTokens      = [int]$usage.total_tokens
                            }
                            Write-Host "Model: $($response.model) | Tokens: $($usage.prompt_tokens) prompt + $($usage.completion_tokens) completion = $($usage.total_tokens) total" -ForegroundColor DarkGray
                        }
                    } catch {
                        Write-Host "OpenAI call failed: $_. Falling back to timestamped message." -ForegroundColor Yellow
                        $commitMessage = "updated several files $datetime"
                    }
                    $apiKey = $null
                }
            }

            # Commit
            Write-Host "Committing..." -ForegroundColor Cyan
            git commit -m $commitMessage
            if ($LASTEXITCODE -ne 0) {
                Write-Host "Commit failed. Aborting before push." -ForegroundColor Red
                throw "Commit failed for '$repositoryPath'."
            }
        } else {
            Write-Host "Nothing to commit." -ForegroundColor Yellow
        }

        # Push existing unpublished commits as well as newly created ones.
        $ahead = git rev-list --count origin/main..HEAD
        if ($LASTEXITCODE -ne 0) { throw "Cannot compare '$repositoryPath' with origin/main." }
        if ([int]$ahead -eq 0) {
            Write-Host "Already pushed." -ForegroundColor DarkGray
            return
        }

        # Push
        Write-Host "Pushing..." -ForegroundColor Cyan
        git push origin main
        if ($LASTEXITCODE -ne 0) {
            Write-Host "Push failed. Local commit is preserved." -ForegroundColor Red
            Write-Host "Run git-update again, or resolve manually with git pull --rebase / git push." -ForegroundColor Yellow
            throw "Push failed for '$repositoryPath'."
        }

        Write-Host "Done." -ForegroundColor Green
    }

    # PowerShell 7 callers may enable native-command errors; keep explicit exit-code handling.
    $PSNativeCommandUseErrorActionPreference = $false
    $originalLocation = Get-Location
    $enteredRepositoryRoot = $false
    try {
        $repositoryRoot = git rev-parse --show-toplevel
        if ($LASTEXITCODE -ne 0 -or -not $repositoryRoot) {
            throw "Navigate to a Git repository or one of its subfolders first: '$($originalLocation.Path)'."
        }

        $repositoryRoot = [IO.Path]::GetFullPath(($repositoryRoot | Select-Object -Last 1).Trim())
        Push-Location -LiteralPath $repositoryRoot
        $enteredRepositoryRoot = $true
        Invoke-GitUpdateRepository
        $script:GitUpdateLastSucceeded = $true
    } catch {
        Write-Warning "git-update stopped: $_"
    } finally {
        if ($enteredRepositoryRoot) {
            Pop-Location
        }
    }
}
