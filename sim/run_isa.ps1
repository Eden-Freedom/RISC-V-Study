[CmdletBinding(DefaultParameterSetName='Single')]
param(
    [Parameter(ParameterSetName='Single')][string]$Test='rv32ui-p-add',
    [Parameter(Mandatory,ParameterSetName='Batch')][switch]$All
)
$ErrorActionPreference = 'Stop'
$cases = @(Get-ChildItem "$PSScriptRoot/../tests/isa/*.S" | Sort-Object Name | ForEach-Object BaseName)
if ($All) {
    if ($cases.Count -ne 47) { throw 'Incomplete ISA suite' }
} elseif ($Test -in $cases) { $cases = @($Test) }
else { throw "Unknown ISA test $Test" }
& "$PSScriptRoot/program.ps1" -Mode isa -Cases $cases
