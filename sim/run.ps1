param([ValidateSet('hold','boot')][string]$Test='hold')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$out=Join-Path $root ('build/sim_'+$Test)
New-Item -ItemType Directory -Force $out | Out-Null
$top=if ($Test -eq 'hold') {'tb_download_hold_s93c'} else {'tb_board_boot_s75e'}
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
    $marker=if ($Test -eq 'hold') {'PASS: DOWNLOAD_HOLD frames=6 high_blocks=1 short_low_rejected=1 release_starts=1 no_reset_no_second_RUN=1'} else {'PASS: S7.5e production board SoC serial CPU GPIO36 reset ownership'}
    if (!$log.Contains($marker) -or $log -match '(?im)^\s*(#\s*)?(\*\*\s*)?(error|fatal):') {throw 'Required PASS marker missing or errors found'}
    Write-Output ('MINIMAL SIM PASS: '+$Test)
} finally {Pop-Location}
