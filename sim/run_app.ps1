param([Parameter(Mandatory)][ValidateSet('simple','hello')][string]$App)
$App = $App.ToLowerInvariant()
& "$PSScriptRoot/program.ps1" -Mode app -Cases $App
