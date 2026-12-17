# powershell project instructions

Read the project documentation and any more specific instructions before editing. Preserve unrelated work.

## Validation

Keep scripts independently usable and preserve supported PowerShell versions. Parse edited scripts and run relevant Pester tests. For GitUpdate changes check the module manifest, exported commands and version. Avoid running administrative scripts against live systems during tests.

## Handoff

Review the diff for credentials and private data. Report tests, compatibility risks and rollback steps. Keep release and deployment settings unchanged unless requested.
