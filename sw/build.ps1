[CmdletBinding(DefaultParameterSetName='Example')]
param(
    [Parameter(Mandatory,ParameterSetName='Example',Position=0)]
    [ValidateSet('simple','hello')][string]$App,
    [Parameter(Mandatory,ParameterSetName='Custom')]
    [string[]]$Source
)
$ErrorActionPreference = 'Stop'
if ($PSCmdlet.ParameterSetName -eq 'Custom') {
    # Resolve relative paths before changing to the project root.
    $sources = foreach ($path in $Source) {
        $file = Get-Item -LiteralPath $path
        if ($file.PSIsContainer -or $file.Extension -ne '.c') { throw "Expected a C file: $path" }
        $file.FullName
    }
    $target = 'custom/' + [IO.Path]::GetFileNameWithoutExtension($Source[0])
} else {
    $target = $App.ToLowerInvariant()
    $sources = if ($App -eq 'hello') {'sw/main.c'} else {'sw/simple.c'}
}
. "$PSScriptRoot/toolchain.ps1"
Push-Location "$PSScriptRoot/.."
try {
    $base = "build/firmware/$target"
    New-Item -Type Directory -Force (Split-Path $base) | Out-Null
    Invoke-RiscvTool gcc ($flags + @('-O1','-g','-std=c11','-ffreestanding','-fno-builtin',
        '-fno-pic','-fno-pie','-fno-stack-protector','-Wall','-Wextra','-Werror',
        "-Wl,-Map,$base.map",'-T','sw/linker.ld','sw/start.S') + $sources + @('-o',"$base.elf"))
    Invoke-RiscvTool objcopy @('-O','binary',"$base.elf","$base.bin")
    Get-Item "$base.bin"
} finally { Pop-Location }
