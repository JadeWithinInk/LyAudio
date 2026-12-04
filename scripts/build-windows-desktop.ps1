[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$desktop = Join-Path $root 'desktop'
$manifest = Join-Path $root 'windows-virtual-mic\Cargo.toml'
Push-Location -LiteralPath $desktop
try {
    & flutter --no-version-check build windows "--$($Configuration.ToLowerInvariant())"
    if ($LASTEXITCODE) { throw "Flutter build failed ($LASTEXITCODE)." }
} finally {
    Pop-Location
}

$bundle = Join-Path $desktop "build\windows\x64\runner\$Configuration"
& cargo build --release --locked --manifest-path $manifest
if ($LASTEXITCODE) { throw "Virtual microphone build failed ($LASTEXITCODE)." }
$metadata = & cargo metadata --locked --format-version 1 --filter-platform x86_64-pc-windows-msvc --manifest-path $manifest
if ($LASTEXITCODE) { throw "Cargo metadata failed ($LASTEXITCODE)." }
$cargoInfo = $metadata | ConvertFrom-Json
$target = $cargoInfo.target_directory
Copy-Item -LiteralPath (Join-Path $target 'release\LyAudioMic.exe') -Destination $bundle -Force
Copy-Item -LiteralPath (Join-Path $target 'release\LyAudioSender.exe') -Destination $bundle -Force
& (Join-Path $PSScriptRoot 'build-windows-aec.ps1') -OutputDirectory $bundle
$oldSender = Join-Path $bundle 'as-cmd.exe'
if (Test-Path -LiteralPath $oldSender) { Remove-Item -LiteralPath $oldSender -Force }
$licenses = Join-Path $bundle 'licenses'
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $licenses 'LyAudio.txt') -Force
foreach ($crate in $cargoInfo.packages) {
    $source = Split-Path -Parent $crate.manifest_path
    $notices = Get-ChildItem -LiteralPath $source -File | Where-Object Name -Match '^(LICENSE|LICENCE|COPYING|NOTICE)([.-]|$)'
    foreach ($notice in $notices) {
        $destination = Join-Path $licenses "LyAudioMic\$($crate.name)-$($crate.version)"
        [IO.Directory]::CreateDirectory($destination) | Out-Null
        Copy-Item -LiteralPath $notice.FullName -Destination $destination -Force
    }
}
Write-Output (Join-Path $bundle 'LyAudio.exe')
