#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_env_template_expander Hidden Grading' {
    It 'expands variables, default values, and escaped literals in a single pass' {
        $tpl = 'host=${HOST}:${PORT:-8443} literal=$${KEEP} empty=${EMPTY:-fallback} nested=${INJECT}'
        $vars = @{ HOST = 'srv01'; EMPTY = ''; INJECT = '${HOST}'; KEEP = 'NO' }
        $out = Expand-ConfigTemplate -Template $tpl -Variables $vars
        $out | Should -Be 'host=srv01:8443 literal=${KEEP} empty=fallback nested=${HOST}'
    }

    It 'throws in -Strict mode for missing variables without defaults, but allows defaults' {
        { Expand-ConfigTemplate -Template 'db=${MISSING_VAR}' -Variables @{} -Strict } | Should -Throw '*MISSING_VAR*'
        Expand-ConfigTemplate -Template 'db=${MISSING_VAR:-sqlite}' -Variables @{} -Strict | Should -Be 'db=sqlite'
        Expand-ConfigTemplate -Template 'db=${MISSING_VAR}' -Variables @{} | Should -Be 'db='
    }
}
