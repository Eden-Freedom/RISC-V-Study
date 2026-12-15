$prefix = 'riscv-none-elf-'
if ($env:RISCV_GCC_BIN) {
    $prefix = Join-Path $env:RISCV_GCC_BIN $prefix
} elseif (!(Get-Command riscv-none-elf-gcc -ErrorAction Ignore)) {
    $prefix = Join-Path $PSScriptRoot '../build/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-'
}
function Invoke-RiscvTool($tool, [string[]]$options) {
    & "$prefix$tool.exe" @options
    if ($LASTEXITCODE) { throw "$tool failed ($LASTEXITCODE)" }
}
$flags = '-march=rv32im_zicsr','-mabi=ilp32','-nostdlib','-mno-relax','-Wl,--no-relax','-msmall-data-limit=0'
