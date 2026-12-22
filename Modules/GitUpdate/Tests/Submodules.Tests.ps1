# Integration tests: only temporary local bare remotes; no network, AI, or live repositories.
Describe 'git-update recursive publishing' {
    BeforeAll {
        $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Public/git-update.ps1'
        . $modulePath

        function Invoke-TestGit {
            & git @args | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "Test fixture git failed: $args" }
        }

        function New-TestTree {
            param([string]$Root, [switch]$Initialize)
            New-Item -ItemType Directory -Path $Root | Out-Null
            $childRemote = Join-Path $Root 'child.git'
            $parentRemote = Join-Path $Root 'parent.git'
            $seed = Join-Path $Root 'seed'
            $parentSeed = Join-Path $Root 'parent-seed'
            $work = Join-Path $Root 'work'
            Invoke-TestGit init --bare --initial-branch=main $childRemote
            Invoke-TestGit init --initial-branch=main $seed
            Set-Content -LiteralPath (Join-Path $seed 'test.txt') -Value 'original'
            Invoke-TestGit -C $seed add .
            Invoke-TestGit -C $seed commit -m seed
            Invoke-TestGit -C $seed remote add origin $childRemote
            Invoke-TestGit -C $seed push -u origin main
            Invoke-TestGit init --bare --initial-branch=main $parentRemote
            Invoke-TestGit init --initial-branch=main $parentSeed
            Set-Content -LiteralPath (Join-Path $parentSeed 'parent.txt') -Value 'parent'
            Invoke-TestGit -C $parentSeed -c protocol.file.allow=always submodule add -b main $childRemote 'child project'
            Invoke-TestGit -C $parentSeed add .
            Invoke-TestGit -C $parentSeed commit -m parent
            Invoke-TestGit -C $parentSeed remote add origin $parentRemote
            Invoke-TestGit -C $parentSeed push -u origin main
            if ($Initialize) {
                Invoke-TestGit -c protocol.file.allow=always clone --recurse-submodules $parentRemote $work
            } else {
                Invoke-TestGit clone $parentRemote $work
            }
            [pscustomobject]@{ Work = $work; Child = (Join-Path $work 'child project'); ParentRemote = $parentRemote; ChildRemote = $childRemote }
        }
    }
    BeforeEach {
        $oldProtocol = $env:GIT_ALLOW_PROTOCOL
        $oldAuthor = $env:GIT_AUTHOR_NAME
        $oldAuthorEmail = $env:GIT_AUTHOR_EMAIL
        $oldCommitter = $env:GIT_COMMITTER_NAME
        $oldCommitterEmail = $env:GIT_COMMITTER_EMAIL
        $env:GIT_ALLOW_PROTOCOL = 'file'
        $env:GIT_AUTHOR_NAME = 'GitUpdate test'
        $env:GIT_AUTHOR_EMAIL = 'test@example.invalid'
        $env:GIT_COMMITTER_NAME = 'GitUpdate test'
        $env:GIT_COMMITTER_EMAIL = 'test@example.invalid'
    }
    AfterEach {
        $env:GIT_ALLOW_PROTOCOL = $oldProtocol
        $env:GIT_AUTHOR_NAME = $oldAuthor
        $env:GIT_AUTHOR_EMAIL = $oldAuthorEmail
        $env:GIT_COMMITTER_NAME = $oldCommitter
        $env:GIT_COMMITTER_EMAIL = $oldCommitterEmail
    }
    It 'commits a modified detached submodule and publishes the parent pointer' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'dirty') -Initialize
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'edited'
        Push-Location $t.Work
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        $childHead = git --git-dir=$($t.ChildRemote) rev-parse main
        $pin = git --git-dir=$($t.ParentRemote) rev-parse 'main:child project'
        $pin | Should Be $childHead
        (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'edited'
        (git -C $t.Child branch --show-current) | Should Be 'main'
    }
    It 'initializes a missing submodule with no manual intervention' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'missing')
        Push-Location $t.Work
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (Test-Path -LiteralPath (Join-Path $t.Child 'test.txt')) | Should Be $true
        (git -C $t.Child branch --show-current) | Should Be 'main'
    }
    It 'does not push a parent after a child push failure and retries the saved child commit' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'retry') -Initialize
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Invoke-TestGit -C $t.Child remote set-url --push origin (Join-Path $TestDrive 'absent.git')
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'retry'
        Push-Location $t.Work
        try {
            git-update -Quick | Out-Host
            (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
            (git -C $t.Child show 'HEAD:test.txt') | Should Be 'retry'
            Invoke-TestGit -C $t.Child remote set-url --push origin $t.ChildRemote
            git-update -Quick | Out-Host
        } finally { Pop-Location }
        (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'retry'
        (git --git-dir=$($t.ParentRemote) rev-parse 'main:child project') | Should Be (git --git-dir=$($t.ChildRemote) rev-parse main)
    }
    It 'preserves a detached unpublished commit and stops the parent' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'detached') -Initialize
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'detached'
        Invoke-TestGit -C $t.Child add .
        Invoke-TestGit -C $t.Child commit -m detached
        $detached = git -C $t.Child rev-parse HEAD
        Push-Location $t.Work
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git -C $t.Child rev-parse HEAD) | Should Be $detached
        (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
    }
    It 'preserves the ordinary repository workflow' {
        $root = Join-Path $TestDrive 'ordinary'
        New-Item -ItemType Directory -Path $root | Out-Null
        $remote = Join-Path $root 'remote.git'
        $work = Join-Path $root 'work'
        Invoke-TestGit init --bare --initial-branch=main $remote
        Invoke-TestGit init --initial-branch=main $work
        Set-Content -LiteralPath (Join-Path $work 'test.txt') -Value 'old'
        Invoke-TestGit -C $work add .
        Invoke-TestGit -C $work commit -m seed
        Invoke-TestGit -C $work remote add origin $remote
        Invoke-TestGit -C $work push -u origin main
        Set-Content -LiteralPath (Join-Path $work 'test.txt') -Value 'new'
        Push-Location $work
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$remote show 'main:test.txt') | Should Be 'new'
    }
}
