# Readies this PowerShell window for `blood build` and `blood test`: . ./windows/setup.ps1
# Finds Visual Studio's tools, then turns the WGSL shaders into the bytecode windows/stage.c embeds.
# Needs naga: cargo install naga-cli --version 23.0.0 --locked
# (24 and later write samplers in a way only Direct3D 12 takes.)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if (-not $env:WindowsSdkVerBinPath) {
    $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'Needs the Visual Studio C++ tools and a Windows SDK' }
    # Newer copies of SDK 26100 include intrin.h from wchar.h. Clang's intrin.h has inline assembly, which
    # Blood 0.0.22 refuses in packages, its own included.
    $kits = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots').KitsRoot10
    $sdk = Get-ChildItem "$kits\Include\10.*\ucrt\wchar.h" |
        Where-Object { -not (Select-String -Quiet -SimpleMatch '<intrin.h>' $_) } |
        ForEach-Object { $_.Directory.Parent.Name } | Sort-Object { [version]$_ } | Select-Object -Last 1
    if (-not $sdk) { throw 'Needs Windows SDK 10.0.22621: winget install Microsoft.WindowsSDK.10.0.22621' }
    cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" $sdk >nul 2>&1 && set" | ForEach-Object {
        $name, $value = $_ -split '=', 2
        Set-Item "env:$name" $value
    }
}
$gen = "$PSScriptRoot\gen"
New-Item -ItemType Directory -Force $gen | Out-Null
$wgsl = "$root\stage.wgsl", "$root\show.wgsl", "$PSScriptRoot\stage.wgsl" | ForEach-Object { [IO.File]::ReadAllText($_) }
[IO.File]::WriteAllText("$gen\all.wgsl", $wgsl -join "`n")
naga "$gen\all.wgsl" "$gen\all.hlsl"
if ($LASTEXITCODE) { throw 'naga failed' }
$fxc = "${env:WindowsSdkVerBinPath}x64\fxc.exe"
$entries = 'cover_all', 'word_v', 'shard_v', 'stage', 'under', 'scene', 'post', 'word_f', 'shard_f', 'above'
$entries | ForEach-Object -Parallel {
    $kind = if ($_ -in 'cover_all', 'word_v', 'shard_v') { 'vs_5_0' } else { 'ps_5_0' }
    $said = & $using:fxc /nologo /O3 /T $kind /E $_ /Fo "$using:gen\$_.cso" "$using:gen\all.hlsl" 2>&1
    if ($LASTEXITCODE) { throw "fxc $($_): $said" }
}
