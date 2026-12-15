param([ValidateSet('I-ADD-01')][string]$Test='I-ADD-01')
& "$PSScriptRoot/program.ps1" -Mode compliance -Cases $Test
