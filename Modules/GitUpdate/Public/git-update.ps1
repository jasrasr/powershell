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
When started inside a checked-out submodule, publishes its updated pointer in each
ancestor by default, only if that ancestor is on main at origin/main and .gitmodules does
not configure another branch. A detached intermediate submodule is safely attached to main
first. Ancestors that already pin the current commit are left alone. Unrelated
staged and unstaged parent changes are not committed. Use -NoParent to opt out.

The OpenAI key comes from the GIT_UPDATE_OPENAI_API_KEY environment variable. If that is
not set and the Bitwarden CLI (bw) is installed and already unlocked in the current
session (BW_SESSION set), the key is read from the Bitwarden item named by
GIT_UPDATE_BW_ITEM (default 'OpenAI - git-update'). The function never unlocks Bitwarden,
never prompts for a password, and never prints the key.

After an AI-generated message, shows the model OpenAI reports it used and the prompt,
completion, and total token counts for the call.

.PARAMETER Quick
Skip AI and use a timestamped commit message.

.PARAMETER NoParent
Do not publish the updated pointer in any containing parent repository. Descendant submodules are still updated.

.EXAMPLE
git-update -NoParent
Publish the current repository and its descendants, without publishing any parent pointers.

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
Revision : 1.6.0
Author   : Jason Lamb (with help from Claude Code CLI)
Created  : 2026-05-05
Modified : 2026-12-30
Changelog:
  1.6.0 publishes affected ancestor pointers by default when started inside a submodule;
        -NoParent opts out; refuses to publish unrelated parent changes or commits;
        handles ignore=all, configured submodule branches and detached intermediates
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
        [switch]$Quick,
        [switch]$NoParent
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
            Assert-GitUpdateSubmoduleBranch -Repository $repositoryPath -Path $path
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
                Connect-GitUpdateMain -Directory $child -Pin $pin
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

    function Assert-GitUpdateSubmoduleBranch {
        param([string]$Repository, [string]$Path)

        $gitmodules = Join-Path $Repository '.gitmodules'
        $modulePaths = @(git config --file $gitmodules --get-regexp '^submodule\..*\.path$')
        if ($LASTEXITCODE -ne 0) { throw "Cannot read .gitmodules in '$Repository'." }
        $moduleKey = $null
        foreach ($modulePath in $modulePaths) {
            if ($modulePath -match '^(submodule\..+\.path)\s+(.+)$' -and $Matches[2] -ceq $Path) {
                $moduleKey = $Matches[1]
                break
            }
        }
        if (-not $moduleKey) { throw "No .gitmodules entry for '$Path'." }
        $branchKey = $moduleKey.Substring(0, $moduleKey.Length - 5) + '.branch'
        $configuredBranch = git config --file $gitmodules --get $branchKey
        if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 1) { throw "Cannot read branch configuration for '$Path'." }
        if ($configuredBranch -and $configuredBranch -cne 'main' -and $configuredBranch -ne '.') {
            throw "Submodule '$(Join-Path $Repository $Path)' is configured for '$configuredBranch', not main. Resolve manually."
        }
    }

    # Attaches a detached submodule (the current location) to main without losing commits or edits.
    function Connect-GitUpdateMain {
        param([string]$Directory, [string]$Pin)

        $branch = git branch --show-current
        if ($LASTEXITCODE -ne 0) { throw "Cannot determine submodule branch '$Directory'." }
        if (-not $branch) {
            $head = git rev-parse HEAD
            if ($LASTEXITCODE -ne 0) { throw "Cannot read detached HEAD in '$Directory'." }
            $dirty = @(git status --porcelain --ignore-submodules=none)
            if ($LASTEXITCODE -ne 0) { throw "Cannot check submodule status '$Directory'." }
            # Never abandon a detached commit or move edits onto a different commit.
            git fetch origin main
            if ($LASTEXITCODE -ne 0) { throw "Cannot fetch origin/main in '$Directory'." }
            if ($head -ne $Pin) {
                git merge-base --is-ancestor $head $Pin
                if ($LASTEXITCODE -ne 0 -or $dirty.Count -gt 0) {
                    throw "Detached submodule '$Directory' has changes or commits outside the pinned history. Preserve them manually and switch to main."
                }
            }
            $localMain = git branch --list main
            if ($LASTEXITCODE -ne 0) { throw "Cannot inspect local main in '$Directory'." }
            $targetRef = if ($localMain) { 'refs/heads/main' } else { 'refs/remotes/origin/main' }
            $target = git rev-parse --verify $targetRef
            if ($LASTEXITCODE -ne 0) { throw "Cannot resolve main in '$Directory'." }
            git merge-base --is-ancestor $head $target
            $headContained = $LASTEXITCODE -eq 0
            if (-not $headContained) {
                git merge-base --is-ancestor $target $head
                if ($LASTEXITCODE -ne 0 -or -not $localMain) {
                    throw "main does not contain detached HEAD in '$Directory'. Resolve manually."
                }
                # main is strictly behind the current pinned HEAD. Advance only its ref
                # (no worktree change), then attach HEAD without disturbing local edits.
                git branch -f main $head
                if ($LASTEXITCODE -ne 0) { throw "Cannot advance main in '$Directory'." }
                $target = $head
            }
            if ($dirty.Count -gt 0 -and $target -ne $head) {
                throw "Detached submodule '$Directory' has edits and main points elsewhere. Switch manually without losing changes."
            }
            if ($localMain) {
                git switch --no-recurse-submodules main
            } else {
                git switch --no-recurse-submodules -c main --track origin/main
            }
            if ($LASTEXITCODE -ne 0) { throw "Cannot switch submodule '$Directory' to main." }
        }
    }

    function Publish-GitUpdateParentPointers {
        $child = (Get-Location).Path
        while ($true) {
            $parent = git -C $child rev-parse --show-superproject-working-tree
            if ($LASTEXITCODE -ne 0) { throw "Cannot determine if '$child' belongs to a parent repository." }
            if (-not $parent) { return }

            $parent = [IO.Path]::GetFullPath($parent)
            $child = [IO.Path]::GetFullPath($child)
            $prefix = $parent.TrimEnd([char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)) + [IO.Path]::DirectorySeparatorChar
            if (-not $child.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Unexpected parent path '$parent' for '$child'."
            }
            $path = $child.Substring($prefix.Length).Replace('\', '/')
            Write-Host "Parent submodule pointer: $parent -> $path" -ForegroundColor Magenta

            # Nothing to publish at this level when both HEAD and origin/main already pin the child commit.
            # origin/main is included so a pointer commit that failed to push is still reported below.
            $childHead = git -C $child rev-parse HEAD
            if ($LASTEXITCODE -ne 0) { throw "Cannot resolve child HEAD in '$child'." }
            $pinned = "^160000 commit $childHead`t"
            $headEntry = git --literal-pathspecs -C $parent ls-tree HEAD -- $path
            $remoteEntry = git --literal-pathspecs -C $parent ls-tree refs/remotes/origin/main -- $path
            if ($headEntry -match $pinned -and $remoteEntry -match $pinned) {
                Write-Host "Parent pointer already current: $path" -ForegroundColor DarkGray
                $child = $parent
                continue
            }

            Assert-GitUpdateSubmoduleBranch -Repository $parent -Path $path

            $branch = git -C $parent branch --show-current
            if ($LASTEXITCODE -ne 0) { throw "Cannot determine branch for parent '$parent'. Child is published." }
            if (-not $branch) {
                # A recursive clone leaves intermediate submodules detached; attach them the same safe way.
                $grandparent = git -C $parent rev-parse --show-superproject-working-tree
                if ($LASTEXITCODE -ne 0) { throw "Cannot determine if '$parent' belongs to a parent repository." }
                if ($grandparent) {
                    $grandparent = [IO.Path]::GetFullPath($grandparent)
                    $parentPath = $parent.Substring($grandparent.TrimEnd([char[]]@('\', '/')).Length + 1).Replace('\', '/')
                    Assert-GitUpdateSubmoduleBranch -Repository $grandparent -Path $parentPath
                    $grandEntry = git --literal-pathspecs -C $grandparent ls-tree HEAD -- $parentPath
                    if ($grandEntry -notmatch '^160000 commit ([0-9a-f]+)\t') {
                        throw "'$grandparent' does not track '$parentPath' as a gitlink in HEAD. Child is published."
                    }
                    $parentPin = $Matches[1]
                    Push-Location -LiteralPath $parent
                    try { Connect-GitUpdateMain -Directory $parent -Pin $parentPin }
                    finally { Pop-Location }
                    $branch = git -C $parent branch --show-current
                }
            }
            if ($branch -cne 'main') {
                throw "Child is published, but parent '$parent' is not on main. Run git-update from the parent when ready."
            }
            $gitDir = git -C $parent rev-parse --absolute-git-dir
            if ($LASTEXITCODE -ne 0) { throw "Cannot inspect parent Git metadata in '$parent'." }
            foreach ($state in 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply', 'sequencer') {
                if (Test-Path -LiteralPath (Join-Path $gitDir $state)) {
                    throw "Parent '$parent' has an in-progress Git operation. Child is published; resolve the parent manually."
                }
            }
            $unmerged = @(git -C $parent ls-files --unmerged)
            if ($LASTEXITCODE -ne 0 -or $unmerged.Count -gt 0) {
                throw "Parent '$parent' has unresolved index entries. Child is published; resolve the parent manually."
            }

            # Never implicitly pull/rebase a parent or push unrelated local commits.
            git -C $parent fetch --no-recurse-submodules origin main
            if ($LASTEXITCODE -ne 0) { throw "Cannot fetch parent '$parent'. Child is already published." }
            $parentHead = git -C $parent rev-parse HEAD
            if ($LASTEXITCODE -ne 0) { throw "Cannot resolve HEAD in '$parent'." }
            $remoteHead = git -C $parent rev-parse FETCH_HEAD
            if ($LASTEXITCODE -ne 0 -or $parentHead -ne $remoteHead) {
                throw "Parent '$parent' is not synchronized with origin/main. Child is published; run git-update from the parent to synchronize and publish the pointer."
            }

            $entry = @(git --literal-pathspecs -C $parent ls-tree HEAD -- $path)
            if ($LASTEXITCODE -ne 0 -or $entry.Count -ne 1 -or $entry[0] -notmatch '^160000 commit ([0-9a-f]+)\t') {
                throw "Parent '$parent' does not track '$path' as a gitlink in HEAD."
            }
            $oldPin = $Matches[1]
            $index = @(git --literal-pathspecs -C $parent ls-files --stage -- $path)
            if ($LASTEXITCODE -ne 0 -or $index.Count -ne 1 -or $index[0] -notmatch '^160000 ([0-9a-f]+) 0\t') {
                throw "Parent '$parent' does not have a normal gitlink for '$path' in its index."
            }
            $indexPin = $Matches[1]
            if ($indexPin -ne $oldPin -and $indexPin -ne $childHead) {
                throw "Parent '$parent' has a different staged pointer for '$path'. Child is published; resolve the staged pointer manually."
            }

            if ($oldPin -ne $childHead) {
                git -C $child merge-base --is-ancestor $oldPin $childHead
                if ($LASTEXITCODE -ne 0) { throw "Child '$child' does not contain the published parent pointer. Refusing to replace it." }

                $short = $childHead.Substring(0, 7)
                # --only commits the named gitlink even when unrelated files are staged.
                # Use a deterministic message; unrelated parent diffs are never sent to AI.
                git --literal-pathspecs -C $parent commit --only -m "Update submodule $path to $short" -- $path
                if ($LASTEXITCODE -ne 0) { throw "Parent pointer commit failed in '$parent'. Child is published." }

                $committedPin = git -C $parent rev-parse "HEAD:$path"
                if ($LASTEXITCODE -ne 0 -or $committedPin -ne $childHead) {
                    throw "Parent pointer verification failed in '$parent'. Local commit is preserved; refusing to push it."
                }
                # Confirm our pointer commit is the only new commit and the only changed path.
                $previous = git -C $parent rev-parse 'HEAD^'
                if ($LASTEXITCODE -ne 0 -or $previous -ne $parentHead) {
                    throw "Unexpected parent history in '$parent'. Local commit is preserved; refusing to push."
                }
                $changed = @(git -c core.quotePath=false -C $parent diff-tree --no-commit-id --name-only -r --ignore-submodules=none HEAD)
                if ($LASTEXITCODE -ne 0 -or $changed.Count -ne 1 -or $changed[0] -cne $path) {
                    throw "Unexpected parent commit paths in '$parent'. Local commit is preserved; refusing to push."
                }
                git -C $parent push origin main
                if ($LASTEXITCODE -ne 0) {
                    throw "Parent push failed in '$parent'. Pointer commit is preserved; run git-update from the parent to retry."
                }
                Write-Host "Published parent pointer: $path @ $short" -ForegroundColor Green
            } else {
                Write-Host "Parent pointer already current: $path" -ForegroundColor DarkGray
            }

            # Process ancestors only, never re-enter sibling/descendant publishing.
            $child = $parent
        }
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
        if (-not $NoParent) {
            Publish-GitUpdateParentPointers
        }
        $script:GitUpdateLastSucceeded = $true
    } catch {
        Write-Warning "git-update stopped: $_"
    } finally {
        if ($enteredRepositoryRoot) {
            Pop-Location
        }
    }
}
