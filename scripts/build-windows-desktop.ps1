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
if ($LASTEXITCODE) { throw "Audio engine build failed ($LASTEXITCODE)." }
$metadata = & cargo metadata --locked --format-version 1 --filter-platform x86_64-pc-windows-msvc --manifest-path $manifest
if ($LASTEXITCODE) { throw "Cargo metadata failed ($LASTEXITCODE)." }
$cargoInfo = $metadata | ConvertFrom-Json
$target = $cargoInfo.target_directory
Copy-Item -LiteralPath (Join-Path $target 'release\LyAudioMic.exe') -Destination $bundle -Force
Copy-Item -LiteralPath (Join-Path $target 'release\LyAudioSender.exe') -Destination $bundle -Force
foreach ($oldFile in 'as-cmd.exe','lyaudio_aec.dll','licenses/lyaudio_aec/speexdsp.txt','licenses/lyaudio_aec/wil.txt') {
    $path = Join-Path $bundle $oldFile
    if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
}
$licenses = Join-Path $bundle 'licenses'
$speexLicenses = Join-Path $licenses 'SpeexDSP'
[IO.Directory]::CreateDirectory($speexLicenses) | Out-Null
foreach ($notice in 'COPYING','NOTICE') {
    Copy-Item -LiteralPath (Join-Path $root "windows-virtual-mic/vendor/speexdsp-1.2.1/$notice") -Destination $speexLicenses -Force
}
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
