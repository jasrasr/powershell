@{
    RootModule            = 'GitUpdate.psm1'
    ModuleVersion         = '1.11.0'
    GUID                  = 'b6f0c1f4-5a1e-4c7e-9a3d-2f8e6d1c4a57'
    Author                = 'Jason Lamb'
    CompanyName           = 'Cooper Machinery Services'
    Description           = 'Update repositories on main with git-update or run it across the approved allowlist with git-update-all.'
    PowerShellVersion     = '5.1'
    CompatiblePSEditions  = @('Desktop', 'Core')
    FunctionsToExport     = @('git-update', 'git-update-all', 'git-release', 'Get-GitUpdateVersion')
    CmdletsToExport       = @()
    VariablesToExport     = @()
    AliasesToExport       = @()

    PrivateData = @{
        PSData = @{
            Tags         = @('git', 'automation')
            # Newest first. List the file revisions shipped in each module version;
            # details live in each Public\*.ps1 file's .NOTES changelog.
            ReleaseNotes = @'
1.11.0 (2026-12-30) git-update 1.6.0, git-update-all 1.10.0. Publish containing parent pointers by default from submodules; -NoParent opts out. Batch updates stay within allowlisted trees.
1.10.0 (2026-12-23) git-update-all 1.9.0. Added GRC-TWIT-SecurityNow-Transcripts to the allowlist.
1.9.0 (2026-12-22) git-update 1.4.0, git-update-all 1.8.0. Recursively update submodules before publishing parents, guard detached HEADs and retry unpublished commits.
1.8.0 (2026-12-15) git-update 1.3.0, git-update-all 1.7.0. Warn and skip repositories outside main.
1.7.1 (2026-12-14) git-update-all 1.6.1. Clone JL-WP-Today-in-History from git.jasr.cloud.
1.7.0 (2026-12-14) git-update-all 1.6.0. Added github-admin and .github to the allowlist and clone prompts for missing repositories.
1.6.1 (2026-12-14) git-update-all 1.5.1. Added the jasrasr profile repository to the allowlist.
1.6.0 (2026-12-10) git-update-all 1.5.0. git-update-all now refreshes the standalone copies (Sync-StandaloneCopies.ps1) at the end, best effort and silent on failure.
1.5.2 (2026-12-10) git-update-all 1.4.5. Added the JL-WP-Today-in-History repository to the git-update-all allowlist.
1.5.1 (2026-12-02) git-update-all 1.4.4. Added the VPS repository to the git-update-all allowlist.
1.5.0 (2026-11-30) git-release 1.0.0. Added a guarded command to push changes and create the version-matched tag that starts the JL WordPress GitHub release workflow.
1.4.0 (2026-10-19) git-update 1.2.0, git-update-all 1.4.2, Get-GitUpdateVersion 1.0.1. git-update can read the OpenAI key from an already-unlocked Bitwarden session when GIT_UPDATE_OPENAI_API_KEY is not set (item from GIT_UPDATE_BW_ITEM, default 'OpenAI - git-update'); never unlocks the vault or prints the key.
1.3.1 (2026-10-19) git-update 1.1.1, git-update-all 1.4.1, Get-GitUpdateVersion 1.0.1. README links to the function files; each function file links back to the README (comments only).
1.3.0 (2026-10-19) git-update 1.1.0, git-update-all 1.4.0, Get-GitUpdateVersion 1.0.1. git-update shows the model and token usage for AI commit messages; git-update-all prints a usage total at the end.
1.2.2 (2026-10-19) git-update 1.0.7, git-update-all 1.3.3, Get-GitUpdateVersion 1.0.1. git-update-all help now states its dependency on git-update.
1.2.1 (2026-10-19) git-update 1.0.7, git-update-all 1.3.2, Get-GitUpdateVersion 1.0.1. Get-Help -Online now opens the GitUpdate module folder on GitHub.
1.2.0 (2026-10-19) git-update 1.0.6, git-update-all 1.3.1, Get-GitUpdateVersion 1.0.0. Added Get-GitUpdateVersion to show the module version, function revisions, and release notes.
1.1.1 (2026-10-19) git-update 1.0.6, git-update-all 1.3.1. Added .LINK (Related Links) entries to the help.
1.1.0 (2026-10-19) git-update 1.0.5, git-update-all 1.3.0. git-update-all no longer hard-codes user paths; it resolves the allowlist under -ParentPath (default $githubpath) and shows info messages when the folder is missing.
1.0.0 (2026-10-19) Initial module. Contains git-update 1.0.5 and git-update-all 1.2.0.
'@
        }
    }
}
