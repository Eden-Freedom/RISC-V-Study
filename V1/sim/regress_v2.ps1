# 从工程根目录调用。每项必须重新编译，运行标志和所有日志都要属于本次执行。
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
$tests = 'isa','muldiv','trap','chain','early','lsu','perf','bht','branch','pipe','ram','ifrom','hold','boot'
$checked = 0

Push-Location -LiteralPath $root
try {
    foreach ($case in $tests) {
        $start = Get-Date
        $dir = Join-Path $root "build/sim_$case"
        & .\sim\run.ps1 -Test $case

        $files = 'compile.log','simulate.log'
        if ($case -eq 'perf') {
            $files = 'rtl.log','tb.log','simulate.log'
        }
        foreach ($name in $files) {
            $file = Get-Item -LiteralPath (Join-Path $dir $name)
            $content = Get-Content -Raw -LiteralPath $file.FullName
            if ($file.LastWriteTime -lt $start -or
                $content -notmatch '(?m)^(# )?Errors: 0, Warnings: 0\s*$' -or
                $content -match '(?im)^\s*(#\s*)?(\*\*\s*)?(error|fatal):') {
                throw "Check $($file.FullName)"
            }
            $checked++
        }

        $log = Join-Path $dir 'simulate.log'
        if ($case -eq 'perf') {
            $patterns = @(
                'P0 cycles=937590 retired=843275 ticks=18751 delta=40'
                'P0 load_wait=37413 store_wait=0 div_wait=0'
                'P0 recovery=56902 if_empty=0 other=0'
                'P0 CPI=1.111844 estimate=3.199693'
                'P42 pairs=69662 raw=3072 held_ok=2289 direct_ok=64301 waw=0 joined=66590'
            )
            foreach ($marker in $patterns) {
                if (!(Select-String -LiteralPath $log -SimpleMatch $marker -Quiet)) {
                    throw "Missing $marker"
                }
            }
        }
        (Select-String -LiteralPath $log -Pattern '^# PASS:|^# V2 |^# P0 |^# P42 pairs|^# UART .*crc').Line
    }
    if ($checked -ne 29) {
        throw "Expected 29 logs, got $checked"
    }
    Write-Output 'PASS: V2 regression tests=14 logs=29'
} finally {
    Pop-Location
}
