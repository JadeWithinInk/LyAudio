[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\server-core\out\sender'),
    [string]$BuildDirectory = (Join-Path $PSScriptRoot '..\server-core\out\windows-build'),
    [string]$VcpkgRoot = $env:VCPKG_ROOT
)

$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\server-core')).Path
$build = [IO.Path]::GetFullPath($BuildDirectory)
$output = [IO.Path]::GetFullPath($OutputDirectory)

if (!$VcpkgRoot) {
    $vcpkg = Get-Command vcpkg.exe -ErrorAction SilentlyContinue
    $VcpkgRoot = if ($vcpkg) { Split-Path -Parent $vcpkg.Source } else { 'C:\vcpkg' }
}
$toolchain = Join-Path $VcpkgRoot 'scripts\buildsystems\vcpkg.cmake'
if (!(Test-Path -LiteralPath $toolchain)) { throw 'Set VCPKG_ROOT to an existing vcpkg checkout.' }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json | ConvertFrom-Json
if (!$vs) { throw 'Install Visual Studio C++ x64 build tools.' }
$vs = @($vs)[0]
$generator = switch (([version]$vs.installationVersion).Major) {
    18 { 'Visual Studio 18 2026' }
    17 { 'Visual Studio 17 2022' }
    default { throw 'Visual Studio 2022 or 2026 is required.' }
}
$cmake = Join-Path $vs.installationPath 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
if (!(Test-Path -LiteralPath $cmake)) { $cmake = (Get-Command cmake.exe -ErrorAction Stop).Source }
$dependencies = Join-Path (Split-Path -Parent $build) 'dependencies'
& $cmake -S $source -B $build -G $generator -A x64 "-DCMAKE_GENERATOR_INSTANCE=$($vs.installationPath)" `
    "-DCMAKE_TOOLCHAIN_FILE=$toolchain" "-DVCPKG_INSTALLED_DIR=$dependencies" `
    -DVCPKG_TARGET_TRIPLET=x64-windows-static-md -DVCPKG_HOST_TRIPLET=x64-windows-static-md `
    -DBUILD_TESTING=OFF
if ($LASTEXITCODE) { throw "Sender configuration failed ($LASTEXITCODE)." }
& $cmake --build $build --config Release --target server-cmd lyaudio_aec --parallel
if ($LASTEXITCODE) { throw "Sender build failed ($LASTEXITCODE)." }

[IO.Directory]::CreateDirectory($output) | Out-Null
Copy-Item -LiteralPath (Join-Path $build 'Release\as-cmd.exe') -Destination (Join-Path $output 'as-cmd.exe') -Force
Copy-Item -LiteralPath (Join-Path $build 'Release/lyaudio_aec.dll') -Destination (Join-Path $output 'lyaudio_aec.dll') -Force
$aecLicenses = Join-Path $output 'licenses/lyaudio_aec'
[IO.Directory]::CreateDirectory($aecLicenses) | Out-Null
foreach ($package in 'speexdsp','wil') {
    Copy-Item -LiteralPath (Join-Path $dependencies "x64-windows-static-md/share/$package/copyright") -Destination (Join-Path $aecLicenses "$package.txt") -Force
}
$licenses = Join-Path $output 'licenses/as-cmd'
[IO.Directory]::CreateDirectory($licenses) | Out-Null
Copy-Item -LiteralPath (Join-Path $source '../LICENSE') -Destination (Join-Path $licenses 'audio-share.txt') -Force
foreach ($package in 'asio','cxxopts','nlohmann-json','protobuf','abseil','utf8-range','fmt','spdlog','wil') {
    $notice = Join-Path $dependencies "x64-windows-static-md/share/$package/copyright"
    Copy-Item -LiteralPath $notice -Destination (Join-Path $licenses "$package.txt") -Force
}
Write-Output (Join-Path $output 'as-cmd.exe')
