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

        function New-NestedTree {
            param([string]$Root)
            New-Item -ItemType Directory -Path $Root | Out-Null
            $remotes = @{}
            foreach ($name in 'leaf', 'middle', 'root') {
                $remotes[$name] = Join-Path $Root "$name.git"
                $seed = Join-Path $Root "$name-seed"
                Invoke-TestGit init --bare --initial-branch=main $remotes[$name]
                Invoke-TestGit init --initial-branch=main $seed
                Set-Content -LiteralPath (Join-Path $seed 'test.txt') -Value $name
                if ($name -eq 'middle') { Invoke-TestGit -C $seed -c protocol.file.allow=always submodule add -b main $remotes['leaf'] leaf }
                if ($name -eq 'root') { Invoke-TestGit -C $seed -c protocol.file.allow=always submodule add -b main $remotes['middle'] middle }
                Invoke-TestGit -C $seed add .
                Invoke-TestGit -C $seed commit -m $name
                Invoke-TestGit -C $seed remote add origin $remotes[$name]
                Invoke-TestGit -C $seed push -u origin main
            }
            $work = Join-Path $Root 'work'
            Invoke-TestGit -c protocol.file.allow=always clone --recurse-submodules $remotes['root'] $work
            [pscustomobject]@{
                Middle = (Join-Path $work 'middle'); Leaf = (Join-Path $work 'middle/leaf')
                LeafRemote = $remotes['leaf']; MiddleRemote = $remotes['middle']; RootRemote = $remotes['root']
            }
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
    It 'publishes only the selected parent gitlink and preserves staged and unstaged files' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'upward') -Initialize
        Invoke-TestGit -C $t.Child switch main
        Set-Content -LiteralPath (Join-Path $t.Work 'parent.txt') -Value 'staged'
        Invoke-TestGit -C $t.Work add parent.txt
        Set-Content -LiteralPath (Join-Path $t.Work 'parent.txt') -Value 'unstaged'
        Set-Content -LiteralPath (Join-Path $t.Work 'untracked.txt') -Value 'untracked'
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'upward'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'upward'
        (git --git-dir=$($t.ParentRemote) rev-parse 'main:child project') | Should Be (git --git-dir=$($t.ChildRemote) rev-parse main)
        (git --git-dir=$($t.ParentRemote) show 'main:parent.txt') | Should Be 'parent'
        (git -C $t.Work show ':parent.txt') | Should Be 'staged'
        (Get-Content -LiteralPath (Join-Path $t.Work 'parent.txt')) | Should Be 'unstaged'
        (git -C $t.Work ls-files --others --exclude-standard) | Should Be 'untracked.txt'
        (git --git-dir=$($t.ParentRemote) diff-tree --no-commit-id --name-only -r main) | Should Be 'child project'
    }
    It 'supports -NoParent and later publishes the pending pointer without another child commit' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'no-parent') -Initialize
        Invoke-TestGit -C $t.Child switch main
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'optout'
        Push-Location $t.Child
        try {
            git-update -Quick -NoParent | Out-Host
            (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
            (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'optout'
            $published = git --git-dir=$($t.ChildRemote) rev-parse main
            git-update -Quick | Out-Host
            (git --git-dir=$($t.ChildRemote) rev-parse main) | Should Be $published
            (git --git-dir=$($t.ParentRemote) rev-parse 'main:child project') | Should Be $published
        } finally { Pop-Location }
    }
    It 'does not modify a parent that is on another branch' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'parent-branch') -Initialize
        Invoke-TestGit -C $t.Child switch main
        Invoke-TestGit -C $t.Work switch -c review
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'branch'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'branch'
        (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
        (git -C $t.Work rev-parse HEAD) | Should Be $start
        (git -C $t.Work branch --show-current) | Should Be 'review'
    }
    It 'does not push unrelated unpublished parent commits' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'parent-ahead') -Initialize
        Invoke-TestGit -C $t.Child switch main
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Set-Content -LiteralPath (Join-Path $t.Work 'parent.txt') -Value 'local only'
        Invoke-TestGit -C $t.Work add parent.txt
        Invoke-TestGit -C $t.Work commit -m 'local only'
        $local = git -C $t.Work rev-parse HEAD
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'ahead'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.ChildRemote) show 'main:test.txt') | Should Be 'ahead'
        (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
        (git -C $t.Work rev-parse HEAD) | Should Be $local
    }
    It 'never publishes a parent pointer when a direct child push fails' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'upward-failure') -Initialize
        Invoke-TestGit -C $t.Child switch main
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Invoke-TestGit -C $t.Child remote set-url --push origin (Join-Path $TestDrive 'absent.git')
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'unpublished'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git -C $t.Child show 'HEAD:test.txt') | Should Be 'unpublished'
        (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
        (git -C $t.Work rev-parse HEAD) | Should Be $start
    }
    It 'publishes the pointer of a submodule configured with ignore = all' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'ignore-all') -Initialize
        Invoke-TestGit -C $t.Work config -f .gitmodules 'submodule.child project.ignore' all
        Invoke-TestGit -C $t.Work commit -am ignore
        Invoke-TestGit -C $t.Work push origin main
        Invoke-TestGit -C $t.Child switch main
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'ignored'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.ParentRemote) rev-parse 'main:child project') | Should Be (git --git-dir=$($t.ChildRemote) rev-parse main)
    }
    It 'does not publish a pointer when the parent configures another submodule branch' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'configured-branch') -Initialize
        Invoke-TestGit -C $t.Work config -f .gitmodules 'submodule.child project.branch' release
        Invoke-TestGit -C $t.Work commit -am release
        Invoke-TestGit -C $t.Work push origin main
        Invoke-TestGit -C $t.Child switch main
        $start = git --git-dir=$($t.ParentRemote) rev-parse main
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'release'
        Push-Location $t.Child
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.ParentRemote) rev-parse main) | Should Be $start
        (git -C $t.Work rev-parse HEAD) | Should Be $start
    }
    It 'succeeds from a child when a parent on another branch needs no pointer change' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'current-branch') -Initialize
        Invoke-TestGit -C $t.Child switch main
        Invoke-TestGit -C $t.Work switch -c review
        Push-Location $t.Child
        try { $out = git-update -Quick 3>&1 } finally { Pop-Location }
        @($out | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should Be 0
    }
    It 'still warns from a child when the parent holds an unpushed pointer commit' {
        $t = New-TestTree -Root (Join-Path $TestDrive 'unpushed-pointer') -Initialize
        Invoke-TestGit -C $t.Child switch main
        Invoke-TestGit -C $t.Work remote set-url --push origin (Join-Path $TestDrive 'absent.git')
        Set-Content -LiteralPath (Join-Path $t.Child 'test.txt') -Value 'unpushed'
        Push-Location $t.Child
        try {
            git-update -Quick | Out-Host
            $out = git-update -Quick 3>&1
        } finally { Pop-Location }
        @($out | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Count | Should Be 1
    }
    It 'publishes through a detached intermediate submodule' {
        $t = New-NestedTree -Root (Join-Path $TestDrive 'nested')
        Invoke-TestGit -C $t.Leaf switch main
        Set-Content -LiteralPath (Join-Path $t.Leaf 'test.txt') -Value 'nested'
        Push-Location $t.Leaf
        try { git-update -Quick | Out-Host } finally { Pop-Location }
        (git --git-dir=$($t.MiddleRemote) rev-parse 'main:leaf') | Should Be (git --git-dir=$($t.LeafRemote) rev-parse main)
        (git --git-dir=$($t.RootRemote) rev-parse 'main:middle') | Should Be (git --git-dir=$($t.MiddleRemote) rev-parse main)
        (git -C $t.Middle branch --show-current) | Should Be 'main'
    }
}
