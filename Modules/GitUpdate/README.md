# GitUpdate

PowerShell module for keeping Git repositories in sync with one command.

| Command | What it does |
|---|---|
| [`git-update`](Public/git-update.ps1) | In the current repo: pull (rebase + autostash), stage all, commit, push to `origin/main`. Writes the commit message with OpenAI from the staged diff, or uses a timestamped message with `-Quick`. |
| [`git-update-all`](Public/git-update-all.ps1) | Prompts to clone missing allowlisted repositories under `$githubpath` and runs `git-update` in the available repositories. Prints a total of the AI model and tokens used at the end. |
| `Get-GitUpdateVersion` | Shows the module version and each function's revision. `-ReleaseNotes` shows the release history. |

Works in Windows PowerShell 5.1 and PowerShell 7.

## Layout

```
Modules\GitUpdate\
  GitUpdate.psd1                 manifest: ModuleVersion, exported functions, ReleaseNotes
  GitUpdate.psm1                 loads Public\*.ps1 and exports the commands
  Public\git-update.ps1          one function per file, each with its own help and revision
  Public\git-update-all.ps1
  Public\Get-GitUpdateVersion.ps1
  Public\git-release.ps1            WordPress project release command
  README.md
```

Source files: [`Public/git-update.ps1`](Public/git-update.ps1) and [`Public/git-update-all.ps1`](Public/git-update-all.ps1). Each of them has a comment at the top that links back to this README.

`git-update-all` runs `git clone` after confirmation and delegates branch checks, pulls, commits, pushes, and commit messages to `git-update`. Both commands warn with the repository path and skip the update when a branch other than `main` is checked out or HEAD is detached. The batch continues with the next repository.

Submodules are included by default, including scheduled `git-update-all` runs. The command pulls the parent without recursive checkout, discovers tracked gitlinks, initializes missing children, and updates descendants before publishing the parent. A detached child is attached to `main` only when its checked-out commit and edits can be preserved. Other branches, unsafe detached commits, conflicts and child push failures stop publication of that parent tree; the batch continues. Existing unpublished commits are retried even when there is nothing new to commit. Child AI calls contribute to the batch totals. Only use this auto-publishing command for repositories and submodules you intend to push to `origin/main`.

When run directly inside an initialized submodule on `main`, `git-update` also updates its containing parent pointer by default, continuing up through nested ancestors. Each ancestor that needs a new pointer must be on `main`, synchronized with `origin/main`, free of unresolved Git operations, and must not configure another branch for the submodule in `.gitmodules`. A detached intermediate submodule (normal after a recursive clone) is attached to `main` when that loses no commits or edits. Ancestors that already pin the current commit are skipped. Only the affected gitlink is committed (a deterministic message, without an AI call); unrelated staged or unstaged files remain untouched. If the parent cannot be published, the child remains published and a warning explains how to continue from the parent root. A standalone clone has no containing parent. Run `git-update -NoParent` to publish the current repository and its descendants only. `git-update-all` always keeps updates scoped to its allowlisted trees.

Run the isolated integration tests with `Invoke-Pester -Path ./Modules/GitUpdate/Tests/Submodules.Tests.ps1` from the repository root. These tests use temporary local Git remotes and `-Quick`, never live repositories or AI calls.

## Requirements

- Git on the PATH, and repositories whose default branch is `main` with an `origin` remote (`git-update` pushes to `origin/main`).
- `$githubpath` defined in the PowerShell profile: the folder that contains your repositories. `git-update-all` uses it as the default `-ParentPath`.
- Optional, for AI commit messages: an OpenAI API key, from either source below. Without a key, or with `-Quick`, a timestamped message is used. Keep the key out of scripts, the profile, and Git. Never paste it into chat or commit it.
  1. The `GIT_UPDATE_OPENAI_API_KEY` environment variable (set at User scope).
  2. Bitwarden, if the variable is not set: the [Bitwarden CLI](https://bitwarden.com/help/cli/) (`bw`) installed, and unlocked in the current terminal (`BW_SESSION` set). `git-update` reads the key with `bw get password` from the item named by `GIT_UPDATE_BW_ITEM` (default `OpenAI - git-update`) into a local variable. It never unlocks the vault, never prompts, and never prints the key. If `bw` is missing or locked, it falls back to the timestamped message.

  To use Bitwarden, unlock it only in your own terminal, then run `git-update`:

  ```powershell
  $env:BW_SESSION = bw unlock --raw
  git-update
  bw lock
  ```

  Do not unlock the vault in a terminal that an AI coding tool can run commands in, and do not set `BW_SESSION` in the profile or at User scope. Whether Bitwarden is approved for storing company API keys is a decision for Cooper IT / InfoSec.

## Loading the module

The shared profile adds this repo's `Modules` folder to `PSModulePath` and imports the module. Equivalent manual steps:

```powershell
$env:PSModulePath += ";$githubpath\powershell\Modules"
Import-Module GitUpdate -Force -DisableNameChecking
```

`-DisableNameChecking` silences the unapproved-verb warning for the `git-update` names. `-Force` re-reads the files from disk, which is how `reload-profile` picks up edits. Without it, an already-loaded module is not reloaded.

If `$githubpath` is not defined or the module folder is missing, the profile prints an info message instead of failing.

## Usage

```powershell
git-update                    # AI commit message
git-update -Quick             # timestamped message, no OpenAI call
git-update-all                # every allowlisted repo under $githubpath
git-update-all -Quick
git-update-all -ParentPath 'D:\Repos'
Get-GitUpdateVersion
Get-GitUpdateVersion -ReleaseNotes
git-release -WhatIf
git-release
Get-Help git-update-all -Full
Get-Help git-update-all -Online     # opens this folder on GitHub
```

The repository allowlist is the `$repositoryNames` list in `Public\git-update-all.ps1`. For each missing repository, answer `y` or `yes` to clone it into `-ParentPath`. The default host is `github.com/jasrasr`. The `$cloneUrlOverrides` map points `JL-WP-Today-in-History` to `git.jasr.cloud`. Press Enter to skip a repository. Successful clones are updated in the same run. If a prompt is unavailable or a clone fails, the command skips that repository and continues.

## WordPress release command

Run git-release from the root of jl-wp-plugins-pack, jl-wp-theme-dark, or jl-wp-updater. It reads the current project version and prepares the matching v-prefixed tag. Review the displayed pending changes, then confirm the prompt to let it run git-update -Quick, which stages, commits, and pushes all changes to main before it creates and pushes the tag. The release workflow then builds the package and publishes the GitHub release.

Use git-release -WhatIf to preview first. This command does not change project versions. Bump the version header (and the pack version constant) and update the project changelog before releasing. It checks that the selected repository, origin URL, main branch, release workflow, and tag are valid, and refuses to reuse an existing tag.

Example:

```powershell
Set-Location 'C:\Users\Jason.Lamb\OneDrive - Cooper Machinery Services\Documents\Github\jl-wp-plugins-pack'
git-release -WhatIf
git-release
```

## Versions

- **Module version:** `ModuleVersion` in `GitUpdate.psd1`. This is what `Get-Command` and `Get-Module` show. It goes up for any change to the module.
- **File revisions:** the `Revision` and `Modified` lines and the changelog in each function's `.NOTES`. PowerShell does not track these; `Get-GitUpdateVersion` reads them from the help text, so keep the `Revision :` and `Modified :` format.
- **Release notes:** `PrivateData.PSData.ReleaseNotes` in the manifest, newest first, each line listing the file revisions shipped.

## Release routine

1. Edit the function file. In its `.NOTES`, bump `Revision`, set `Modified`, and add a changelog line.
2. Bump `ModuleVersion` in `GitUpdate.psd1`: patch for a fix or docs change, minor for a new feature or parameter, major for a breaking change.
3. Add a line at the top of `ReleaseNotes`: `<module version> (<date>) <function> <revision>, ...` plus a short description.
4. Reload and check: `reload-profile` (or `Import-Module GitUpdate -Force -DisableNameChecking`), then `Get-GitUpdateVersion`.
5. Test before pushing. Use a throwaway repo with a local bare remote, not real repositories, for anything that touches the commit or push path.
6. Regenerate the standalone copies: `.\Sync-StandaloneCopies.ps1` (run it from this folder). Use `-Check` to see whether they have drifted.
7. Commit and push (`git-update`).

Adding a new command: create `Public\<Name>.ps1` with comment-based help (`.SYNOPSIS`, `.DESCRIPTION`, `.EXAMPLE`, `.LINK`, `.NOTES` with `Revision` and `Modified`), then add the name to `Export-ModuleMember` in `GitUpdate.psm1` and to `FunctionsToExport` in `GitUpdate.psd1`.

## Related

The standalone scripts [`Miscellaneous/git-update.ps1`](../../Miscellaneous/git-update.ps1) and [`Miscellaneous/git-update-all.ps1`](../../Miscellaneous/git-update-all.ps1) in this repo are the original dot-source versions. They are kept for anyone who does not want a module. They are generated from this module by `Sync-StandaloneCopies.ps1`, so they always match it except for a header note and a dot-source loader in `git-update-all`. Do not edit them by hand; edit `Public\` and re-run the sync script.
