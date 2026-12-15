# 只读两个原始下载日志。分别核对下载映像、参数、计时和 CRC，只有 performance 计分。
param(
    [Parameter(Mandatory)][string]$Performance,
    [Parameter(Mandatory)][string]$Validation
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Read-CoreMarkField {
    param([string]$Text, [string]$Label)
    $pattern = '(?m)^' + [regex]::Escape($Label) + '[ \t]*:[ \t]*([^\r\n]+)'
    $found = [regex]::Matches($Text, $pattern)
    if ($found.Count -ne 1) {
        throw "Missing or repeated field $Label"
    }
    return $found[0].Groups[1].Value.Trim()
}

function Test-CoreMarkCapture {
    param([string]$Path, [string]$Mode)
    $log = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json
    $text = [string]$log.application_text
    $flags = '-O2 -fno-common -funroll-loops -finline-functions --param max-inline-insns-auto=20 -falign-functions=4 -falign-jumps=4 -falign-loops=4'
    if ($Mode -eq 'performance') {
        $bytes = 31968
        $image = '17EB6DA3'
        $crc = '0xe9f5','0xe714','0x1fd7','0x8e3a','0x988c'
    } else {
        $bytes = 31976
        $image = '5546A162'
        $crc = '0x18f2','0xe3c1','0x0747','0x8d84','0xd1af'
    }
    if ($log.verified -ne $true -or $log.run_ack -ne $true -or $log.passed -ne $true -or
        $log.image_bytes -ne $bytes -or $log.image_crc -ne $image) {
        throw "$Mode download or RUN ACK not confirmed"
    }
    if (!$text.Contains("2K $Mode run parameters for coremark.") -or
        !$text.Contains('Correct operation validated. See readme.txt for run and reporting rules.') -or
        $text -match 'ERROR!|Errors detected|Cannot validate') {
        throw "$Mode parameter or validation error"
    }
    $fields = [ordered]@{
        'CoreMark Size'     = '666'
        'Iterations'        = '10000'
        'Compiler version'  = 'GCC8.3.0'
        'Compiler flags'    = $flags
        'Memory location'   = 'STATIC'
        'seedcrc'           = $crc[0]
        '[0]crclist'        = $crc[1]
        '[0]crcmatrix'      = $crc[2]
        '[0]crcstate'       = $crc[3]
        '[0]crcfinal'       = $crc[4]
    }
    foreach ($key in $fields.Keys) {
        $actual = Read-CoreMarkField $text $key
        if ($actual -cne $fields[$key]) {
            throw "$Mode $key expected $($fields[$key]) got $actual"
        }
    }
    $raw = Read-CoreMarkField $text 'Total ticks'
    if ($raw -notmatch '^[0-9]+$') {
        throw "Invalid ticks for $Mode"
    }
    $ticks = [long]$raw
    if ($ticks -lt 10000000 -or $ticks -gt 4294967295 -or
        (Read-CoreMarkField $text 'Total time (secs)') -ne [string][math]::Floor($ticks / 1000000.0)) {
        throw "$Mode timer or duration invalid"
    }
    return $ticks
}

$perfTicks = Test-CoreMarkCapture $Performance 'performance'
$validTicks = Test-CoreMarkCapture $Validation 'validation'
Write-Output "CRC and timing OK. performance=$perfTicks validation=$validTicks"
Write-Output ('CoreMark/MHz = {0:F6}' -f (10000.0 * 1000000 / (50 * $perfTicks)))
if ($perfTicks -gt 80000000) {
    throw 'Performance below 2.5 CoreMark/MHz'
}
Write-Output 'PASS: V2 board logs'
