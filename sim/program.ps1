# Shared ModelSim runner. Each case starts with a new DUT and a private log.
param([ValidateSet('isa','compliance','app')]$Mode, [string[]]$Cases)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../sw/toolchain.ps1"
$root = (Resolve-Path "$PSScriptRoot/..").Path
$out = "$root/build/programs/$Mode"
New-Item -Type Directory -Force $out | Out-Null
Push-Location $out
try {
    if (!(Test-Path work/_info)) {
        & vlib work
        if ($LASTEXITCODE) { throw 'vlib failed' }
    }
    $rtl = Get-Content "$PSScriptRoot/rtl.f" | ForEach-Object { Join-Path $root $_ }
    & vlog -quiet "+incdir+$root/rtl/core" @rtl
    if ($LASTEXITCODE) { throw 'RTL compile failed' }
    & vlog -quiet -sv "$root/tb/tb_program.sv"
    if ($LASTEXITCODE) { throw 'Testbench compile failed' }

    $passed = $skipped = 0
    $failed = @()
    foreach ($case in $Cases) {
        if ($case -eq 'rv32ui-p-fence_i') {
            Write-Output "SKIP $case (FENCE.I and writable code required)"
            $skipped++
            continue
        }
        try {
            $kind = $Mode
            $hex = '-O','verilog','--verilog-data-width=4'
            if ($Mode -eq 'app') {
                $kind = $case
                $bin = "$root/build/firmware/$case.bin"
                if (!(Test-Path $bin)) { throw "Run sw/build.ps1 -App $case first" }
                # Raw BIN has no ELF endianness. Convert each little-endian word for readmemh.
                Invoke-RiscvTool objcopy ($hex + @('-I','binary','--reverse-bytes=4',$bin,"$case.rom"))
            } else {
                Invoke-RiscvTool gcc ($flags + @('-T',"$root/tests/isa.ld","$root/tests/$Mode/$case.S",'-o',"$case.elf"))
                Invoke-RiscvTool objcopy ($hex + @('-j','.text',"$case.elf","$case.rom"))
                Invoke-RiscvTool objcopy ($hex + @('-j','.data','--change-addresses=-0x10000000',"$case.elf","$case.ram"))
                if ($Mode -eq 'compliance') {
                    $ref = Get-Content "$root/tests/compliance/$case.reference_output"
                    if ($ref.Count -ne 36 -or ($ref -notmatch '^[0-9a-fA-F]{8}$')) { throw 'Invalid signature reference' }
                    $ref | Set-Content "$case.ref" -Encoding ascii
                }
            }
            Set-Content "$case.log" ''
            & vsim -c work.tb_program "+NAME=$case" "+MODE=$kind" -l "$case.log" -do 'onfinish stop; run -all; quit -f' | Out-Null
            $log = Get-Content "$case.log" -Raw
            if ($LASTEXITCODE -or !$log.Contains("PROGRAM PASS $case ") -or $log -match '(?im)^#?\s*\*\*\s*(error|fatal)') {
                throw "Check build/programs/$Mode/$case.log: $((Get-Content "$case.log" -Tail 12) -join ' ')"
            }
            Get-Content "$case.log" | Where-Object { $_ -match 'PROGRAM PASS|hello world' }
            $passed++
        } catch {
            Write-Warning "$case failed: $_"
            $failed += $case
        }
    }
    Write-Output "PASS=$passed FAIL=$($failed.Count) SKIP=$skipped"
    if ($failed.Count) { throw "Failed: $($failed -join ', ')" }
} finally { Pop-Location }
