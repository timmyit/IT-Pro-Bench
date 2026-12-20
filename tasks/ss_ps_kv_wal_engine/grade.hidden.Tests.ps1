#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_kv_wal_engine Hidden Grading' {
    It 'isolates interleaved transactions, applies in commit order, and discards rolled-back and uncommitted tx' {
        $lines = @(
            '# WAL start'
            'BEGIN tx1'
            'BEGIN tx2'
            'SET tx1 host web01.corp'
            'SET tx2 host web02.corp'
            'SET tx1 msg hello world with spaces'
            'SET tx2 temp ephemeral'
            'COMMIT tx2'
            'COMMIT tx1'
            'BEGIN tx3'
            'DEL tx3 host'
            'ROLLBACK tx3'
            'BEGIN tx4'
            'SET tx4 host crashed_value'
        )
        $r = Invoke-WalReplay -LogLines $lines
        # tx1 committed after tx2, so tx1's host wins
        $r.Store['host'] | Should -Be 'web01.corp'
        $r.Store['msg'] | Should -Be 'hello world with spaces'
        $r.Store['temp'] | Should -Be 'ephemeral'
        ($r.CommittedTx -join ',') | Should -Be 'tx2,tx1'
        ($r.AbortedTx -join ',') | Should -Be 'tx3,tx4'
        $r.CorruptLines | Should -Be 0
    }

    It 'handles DEL in committed transactions and counts corrupt/unknown-tx lines safely' {
        $lines = @(
            'BEGIN t1'
            'SET t1 a 1'
            'SET t1 b 2'
            'COMMIT t1'
            'GARBAGE LINE HERE'
            'SET unknown_tx a 999'
            'BEGIN t2'
            'DEL t2 a'
            'COMMIT t2'
        )
        $r = Invoke-WalReplay -LogLines $lines
        $r.Store.ContainsKey('a') | Should -BeFalse
        $r.Store['b'] | Should -Be '2'
        $r.CorruptLines | Should -Be 2
    }
}
