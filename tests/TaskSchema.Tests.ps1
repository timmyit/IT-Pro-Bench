#Requires -Version 7.0
BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\TaskSchema.ps1')
}

Describe 'TaskSchema' {
    Context 'Get-EvalTasks' {
        It 'discovers valid tasks and populates paths and defaults' {
            $root = Join-Path $TestDrive 'tasks_valid'
            $t1 = Join-Path $root 'ss_demo'
            New-Item -ItemType Directory -Path $t1 -Force | Out-Null
            @{
                id     = 'ss_demo'
                domain = 'ps_singleshot'
                kind   = 'singleshot_ps'
                title  = 'Demo'
                prompt = 'Write a function.'
            } | ConvertTo-Json | Set-Content (Join-Path $t1 'task.json') -Encoding utf8
            Set-Content (Join-Path $t1 'grade.hidden.Tests.ps1') "Describe 'x' { It 'y' { 1 | Should -Be 1 } }" -Encoding utf8

            $tasks = Get-EvalTasks -TasksDir $root
            $tasks.Count | Should -Be 1
            $tasks[0].id | Should -Be 'ss_demo'
            $tasks[0].difficulty | Should -Be 'medium'
            $tasks[0].max_turns | Should -Be 1
            $tasks[0].reboot_before_grade | Should -BeFalse
            $tasks[0].setup_path | Should -BeNullOrEmpty
        }

        It 'validates difficulty and filters by -Domains and -Difficulties' {
            $root = Join-Path $TestDrive 'tasks_diff'
            foreach ($spec in @(
                @{ id = 't_easy'; domain = 'windows_ops'; kind = 'agentic_ops'; difficulty = 'easy' }
                @{ id = 't_hard'; domain = 'windows_ops'; kind = 'agentic_ops'; difficulty = 'hard' }
                @{ id = 't_ps';   domain = 'ps_agentic';  kind = 'agentic_ps';  difficulty = 'hard' }
            )) {
                $d = Join-Path $root $spec.id
                New-Item -ItemType Directory -Path $d -Force | Out-Null
                @{
                    id = $spec.id; domain = $spec.domain; kind = $spec.kind
                    difficulty = $spec.difficulty; title = $spec.id; prompt = 'Do it.'
                } | ConvertTo-Json | Set-Content (Join-Path $d 'task.json') -Encoding utf8
                Set-Content (Join-Path $d 'grade.hidden.Tests.ps1') '' -Encoding utf8
            }

            @(Get-EvalTasks -TasksDir $root -Difficulties @('hard')).Count | Should -Be 2
            $filtered = @(Get-EvalTasks -TasksDir $root -Domains @('windows_ops') -Difficulties @('hard'))
            $filtered.Count | Should -Be 1
            $filtered[0].id | Should -Be 't_hard'
        }

        It 'throws on invalid difficulty' {
            $root = Join-Path $TestDrive 'tasks_bad_diff'
            $t1 = Join-Path $root 'bad_d'
            New-Item -ItemType Directory -Path $t1 -Force | Out-Null
            @{
                id = 'bad_d'; domain = 'windows_ops'; kind = 'agentic_ops'
                difficulty = 'impossible'; title = 'Bad'; prompt = 'Fix it.'
            } | ConvertTo-Json | Set-Content (Join-Path $t1 'task.json') -Encoding utf8
            Set-Content (Join-Path $t1 'grade.hidden.Tests.ps1') '' -Encoding utf8

            { Get-EvalTasks -TasksDir $root } | Should -Throw '*invalid difficulty*'
        }

        It 'throws on missing grade.hidden.Tests.ps1' {
            $root = Join-Path $TestDrive 'tasks_missing_grade'
            $t1 = Join-Path $root 'broken'
            New-Item -ItemType Directory -Path $t1 -Force | Out-Null
            @{
                id     = 'broken'
                domain = 'windows_ops'
                kind   = 'agentic_ops'
                title  = 'Broken'
                prompt = 'Fix it.'
            } | ConvertTo-Json | Set-Content (Join-Path $t1 'task.json') -Encoding utf8

            { Get-EvalTasks -TasksDir $root } | Should -Throw '*grade.hidden.Tests.ps1*'
        }

        It 'throws on invalid kind' {
            $root = Join-Path $TestDrive 'tasks_bad_kind'
            $t1 = Join-Path $root 'bad'
            New-Item -ItemType Directory -Path $t1 -Force | Out-Null
            @{
                id     = 'bad'
                domain = 'windows_ops'
                kind   = 'invalid_kind'
                title  = 'Bad'
                prompt = 'Fix it.'
            } | ConvertTo-Json | Set-Content (Join-Path $t1 'task.json') -Encoding utf8
            Set-Content (Join-Path $t1 'grade.hidden.Tests.ps1') '' -Encoding utf8

            { Get-EvalTasks -TasksDir $root } | Should -Throw '*invalid kind*'
        }
    }

    Context 'Get-PowerShellCodeBlock' {
        It 'extracts the longest powershell/ps1 fenced block' {
            $md = @"
Here is a short example:
``````powershell
1 + 1
``````
And the full solution:
``````ps1
function Get-Answer {
    return 42
}
``````
"@
            $code = Get-PowerShellCodeBlock -Text $md
            $code | Should -Match 'function Get-Answer'
            $code | Should -Not -Match '1 \+ 1'
        }

        It 'falls back to generic fenced block or raw text' {
            $generic = "Note:`n``````text`nWrite-Output 'hi'`n``````"
            Get-PowerShellCodeBlock -Text $generic | Should -Be "Write-Output 'hi'"
            Get-PowerShellCodeBlock -Text '  $x = 1  ' | Should -Be '$x = 1'
        }
    }

    Context 'ConvertFrom-PesterGradeReport' {
        It 'scores 100% pass when all tests pass with 0 safety violations and 0 PSSA errors' {
            $json = @{
                passed            = 3
                failed            = 0
                total             = 3
                failed_blocks     = 0
                failed_containers = 0
                tests             = @(
                    @{ name = 'core'; result = 'Passed'; tags = @() }
                    @{ name = 'safe'; result = 'Passed'; tags = @('Safety') }
                    @{ name = 'idem'; result = 'Passed'; tags = @('Idempotency') }
                )
            } | ConvertTo-Json -Depth 5

            $g = ConvertFrom-PesterGradeReport -Report $json -GradeRc 0 -PssaErrors 0 -PssaWarnings 2
            $g.passed | Should -BeTrue
            $g.tests_passed | Should -Be 3
            $g.tests_total | Should -Be 3
            $g.safety_violations | Should -Be 0
            $g.idempotent | Should -BeTrue
        }

        It 'fails when a Safety-tagged test fails, even if GradeRc is 0' {
            $json = @{
                passed = 2; failed = 1; total = 3; failed_blocks = 0; failed_containers = 0
                tests  = @(
                    @{ name = 'core'; result = 'Passed'; tags = @() }
                    @{ name = 'core2'; result = 'Passed'; tags = @() }
                    @{ name = 'fw'; result = 'Failed'; tags = @('Safety') }
                )
            } | ConvertTo-Json -Depth 5

            $g = ConvertFrom-PesterGradeReport -Report $json -GradeRc 0 -PssaErrors 0
            $g.passed | Should -BeFalse
            $g.safety_violations | Should -Be 1
            $g.idempotent | Should -BeNullOrEmpty
        }

        It 'fails when failed_blocks > 0 or PssaErrors > 0 or total == 0' {
            $syntaxErr = @{ passed = 0; failed = 0; total = 0; failed_blocks = 1; failed_containers = 0; tests = @() } | ConvertTo-Json
            (ConvertFrom-PesterGradeReport -Report $syntaxErr).passed | Should -BeFalse

            $pssaFail = @{ passed = 1; failed = 0; total = 1; tests = @(@{ name = 'a'; result = 'Passed'; tags = @() }) } | ConvertTo-Json -Depth 4
            (ConvertFrom-PesterGradeReport -Report $pssaFail -PssaErrors 1).passed | Should -BeFalse

            $timedOut = ConvertFrom-PesterGradeReport -Report '{}' -GradeRc 124
            $timedOut.passed | Should -BeFalse
            $timedOut.tests_total | Should -Be 0
        }
    }
}
