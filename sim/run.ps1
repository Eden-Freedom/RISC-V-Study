param([ValidateSet('hold','boot','perf','ifrom','pipe','ram','lsu','branch','bht','early','chain','isa','muldiv','trap')][string]$Test='hold')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if ($Test -eq 'perf') {
    # 1. 固定本轮镜像。地址和 CRC 只对该版本有效。
    $bin = Join-Path $root 'build/images10/performance/coremark.bin'
    if (!(Test-Path -LiteralPath $bin -PathType Leaf)) {
        throw '请先在工程根目录运行 bash verify/images.sh，生成两套 CoreMark 固件。'
    }
    $expected = '0365BFBBFB356EB20F7EC7F0F8777E67B072FAFDE7EFD0F9494BEF59E495F19B'
    $hash = (Get-FileHash -LiteralPath $bin -Algorithm SHA256).Hash
    if ($hash -ne $expected) {
        throw "Unexpected coremark.bin SHA256: $hash"
    }

    # 2. 每个 ROM 字使用一行 8 位十六进制数，低地址字节在最低位。
    $out = Join-Path $root 'build/sim_perf'
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $bytes = [IO.File]::ReadAllBytes($bin)
    if ($bytes.Length -ne 31968 -or ![BitConverter]::IsLittleEndian) {
        throw 'Check image length and host byte order'
    }

    $words = for ($i = 0; $i -lt $bytes.Length; $i += 4) {
        [BitConverter]::ToUInt32($bytes, $i).ToString('X8')
    }
    $words | Set-Content -LiteralPath (Join-Path $out 'coremark.hex') -Encoding ascii

    # 3. 保留原 RTL 清单。只有新顶层按 SystemVerilog 编译。
    $sources = foreach ($file in Get-Content (Join-Path $PSScriptRoot 'rtl.f')) {
        Join-Path $root $file
    }
    $tb = Join-Path $root 'tb/tb_coremark_perf.sv'
    Push-Location $out
    try {
        if (!(Test-Path -LiteralPath 'work/_info')) {
            & vlib work
            if ($LASTEXITCODE -ne 0) {
                throw 'vlib failed'
            }
        }

        & vlog -work work ('+incdir+' + (Join-Path $root 'rtl/core')) @sources -l rtl.log
        if ($LASTEXITCODE -ne 0) {
            throw 'RTL compile failed'
        }

        & vlog -sv -work work $tb -l tb.log
        if ($LASTEXITCODE -ne 0) {
            throw 'TB compile failed'
        }

        # 4. 每次运行先清空本配置的日志，防止误读旧 PASS。
        Set-Content -LiteralPath 'simulate.log' -Value '' -Encoding ascii
        $commands = 'onfinish stop; run -all; quit -f'
        & vsim -c work.tb_coremark_perf -l simulate.log -do $commands
        if ($LASTEXITCODE -ne 0) {
            throw 'Simulation failed'
        }

        $log = Get-Content -LiteralPath 'simulate.log' -Raw
        if (!$log -or !$log.Contains('PASS: P0 SHORT PROFILE ONLY')) {
            throw 'Missing P0 PASS'
        }
        if ($log -match '(?im)^\s*(#\s*)?(\*\*\s*)?(error|fatal)\s*:') {
            throw 'ModelSim reported an error'
        }
        Write-Output "P0 short profile OK, SHA256=$hash"
    } finally {
        Pop-Location
    }
    return
}
$out=Join-Path $root ('build/sim_'+$Test)
New-Item -ItemType Directory -Force $out | Out-Null
switch ($Test) {
    'hold'  { $top = 'tb_download_hold_s93c' }
    'boot'  { $top = 'tb_board_boot_s75e' }
    'ifrom' { $top = 'tb_ifrom_p11' }
    'pipe'  { $top = 'tb_frontend_p12' }
    'ram'   { $top = 'tb_ram_p21' }
    'lsu'   { $top = 'tb_lsu_p22' }
    'branch' { $top = 'tb_branch_p31' }
    'bht'    { $top = 'tb_bht_p32' }
    'early'  { $top = 'tb_early_p4' }
    'chain'  { $top = 'tb_chain_p42' }
    'isa'    { $top = 'tb_isa_v2' }
    'muldiv' { $top = 'tb_muldiv_v2' }
    'trap'   { $top = 'tb_trap_v2' }
}
$sources=@(Get-Content (Join-Path $PSScriptRoot 'rtl.f') | ForEach-Object {Join-Path $root $_})
$sources+=Join-Path $root ('tb/'+$top+'.v')
Push-Location $out
try {
    if (!(Test-Path 'work/_info')) { & vlib work; if ($LASTEXITCODE -ne 0) {throw 'vlib failed'} }
    & vlog -work work ('+incdir+'+(Join-Path $root 'rtl/core')) @sources -l compile.log
    if ($LASTEXITCODE -ne 0) {throw 'Compile failed'}
    & vsim -c ('work.'+$top) ('+VECTOR_DIR='+(Join-Path $root 'sim/vectors/download_hold')) -l simulate.log -do 'onfinish stop; run -all; quit -f'
    if ($LASTEXITCODE -ne 0) {throw 'Simulation failed'}
    $log=Get-Content simulate.log -Raw
    switch ($Test) {
        'hold' {
            $marker = 'PASS: DOWNLOAD_HOLD frames=6 high_blocks=1 short_low_rejected=1 release_starts=1 no_reset_no_second_RUN=1'
        }
        'boot' {
            $marker = 'PASS: S7.5e production board SoC serial CPU GPIO36 reset ownership'
        }
        'ifrom' {
            $marker = 'PASS: P11 IF ROM direct'
        }
        'pipe' {
            $marker = 'PASS: P12 frontend'
        }
        'ram' {
            $marker = 'PASS: P21 RAM direct'
        }
        'lsu' {
            $marker = 'PASS: P22 LSU'
        }
        'branch' {
            $marker = 'PASS: P31 control'
        }
        'bht' {
            $marker = 'PASS: P32 BHT'
        }
        'early' {
            $marker = 'PASS: P4 early'
        }
        'isa' {
            $marker = 'PASS: V2 isa retired=50 div_req=0 div_rsp=0'
        }
        'muldiv' {
            $marker = 'PASS: V2 muldiv retired=336 div_req=82 div_rsp=82'
        }
        'trap' {
            $marker = 'PASS: V2 trap illegal=4 irq=3 div=3 mret=7 stores=3'
        }
        'chain' {
            $marker = 'PASS: P42 chain'
        }
    }
    if (!$log.Contains($marker) -or $log -match '(?im)^\s*(#\s*)?(\*\*\s*)?(error|fatal):') {throw 'Required PASS marker missing or errors found'}
    Write-Output ('MINIMAL SIM PASS: '+$Test)
} finally {Pop-Location}
