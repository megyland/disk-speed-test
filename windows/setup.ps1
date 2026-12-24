# Readies this PowerShell window for `blood build` and `blood test`: . ./windows/setup.ps1
# Finds Visual Studio's tools, fetches a Windows SDK (200 MB, once) into windows/gen, then turns the
# WGSL shaders into the bytecode windows/stage.c embeds.
# Needs naga: cargo install naga-cli --version 23.0.0 --locked
# (24 and later write samplers in a way only Direct3D 12 takes.)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if (-not $env:WindowsSdkVerBinPath) {
    $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'Needs the Visual Studio C++ tools and a Windows SDK' }
    cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul 2>&1 && set" | ForEach-Object {
        $name, $value = $_ -split '=', 2
        Set-Item "env:$name" $value
    }
}
$gen = "$PSScriptRoot\gen"
New-Item -ItemType Directory -Force $gen | Out-Null

# Newer copies of SDK 26100 include intrin.h from wchar.h. Clang's intrin.h has inline assembly, which
# Blood 0.0.22 refuses in packages, its own included. So build with the headers and libraries of 22621,
# which Microsoft also publishes as plain zip files.
$sdk = "$gen\sdk-10.0.22621.3233"
if (-not (Test-Path $sdk)) {
    $new = "$sdk.new"
    if (Test-Path $new) { Remove-Item -Recurse $new }
    New-Item -ItemType Directory $new | Out-Null
    $packages = @(
        @('microsoft.windows.sdk.cpp', 'e4efe1768ea61f4f999dbef61b09895320629f975f9ceed8290a9633e0c31623', 'c/Include'),
        @('microsoft.windows.sdk.cpp.x64', 'f8475cf8654763dd5d5db050b99788ef3ceae4436a2fba8fe4ea3b022c656e19', 'c/ucrt', 'c/um')
    )
    foreach ($package in $packages) {
        $name, $hash, $folders = $package
        $zip = "$gen\$name.zip"
        curl.exe -fsSLo $zip "https://api.nuget.org/v3-flatcontainer/$name/10.0.22621.3233/$name.10.0.22621.3233.nupkg"
        if ($LASTEXITCODE) { throw "could not download $name" }
        if ((Get-FileHash $zip).Hash -ne $hash) { throw "wrong checksum: $name" }
        & "$env:SystemRoot\System32\tar.exe" -xf $zip -C $new $folders
        if ($LASTEXITCODE) { throw "could not unpack $name" }
        Remove-Item $zip
    }
    Rename-Item $new $sdk
}
$env:INCLUDE = "${env:VCToolsInstallDir}include;" + (('ucrt', 'um', 'shared' | ForEach-Object { "$sdk\c\Include\10.0.22621.0\$_" }) -join ';')
$env:LIB = "${env:VCToolsInstallDir}lib\x64;$sdk\c\ucrt\x64;$sdk\c\um\x64"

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
