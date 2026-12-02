[CmdletBinding()]
param(
    [string]$Executable = (Join-Path $PSScriptRoot '../windows-virtual-mic/target/release/LyAudioMic.exe'),
    [string]$Diagnostics = (Join-Path $PSScriptRoot '../mic-diagnostics')
)

$ErrorActionPreference = 'Stop'
$bridge = (Resolve-Path -LiteralPath $Executable).Path
$dir = (New-Item -ItemType Directory -Path $Diagnostics -Force).FullName
$probe = Join-Path $PSScriptRoot 'capture-virtual-mic.py'

foreach ($mode in 'tone', 'phone') {
    $stopName = "$mode-$([Guid]::NewGuid().ToString('N')).stop"
    $stop = Join-Path $dir $stopName
    $arguments = @($mode, '--attach', '--stop-file', $stopName)
    if ($mode -eq 'phone') {
        $arguments += '--bind','127.0.0.1:65529'
    }
    $stdout = Join-Path $dir "$mode.stdout.txt"
    $stderr = Join-Path $dir "$mode.stderr.txt"
    $process = Start-Process -FilePath $bridge -ArgumentList $arguments -WorkingDirectory $dir -RedirectStandardOutput $stdout -RedirectStandardError $stderr -WindowStyle Hidden -PassThru
    try {
        & python -u $probe $mode --pid $process.Id --report (Join-Path $dir "$mode-capture.json")
        if ($LASTEXITCODE -ne 0) { throw "WASAPI verification failed for $mode (exit $LASTEXITCODE)" }
    } finally {
        try {
            $pattern = 'LyAudio|VID_1209|usbip|USB/IP'
            $devices = Get-PnpDevice -PresentOnly | Where-Object {
                $_.FriendlyName -match $pattern -or $_.InstanceId -match $pattern
            }
            $drivers = Get-CimInstance -ClassName Win32_PnPSignedDriver | Where-Object {
                $_.DeviceName -match $pattern -or $_.DeviceID -match $pattern
            }
            $devices | ForEach-Object {
                $_ | Select-Object FriendlyName, InstanceId, Class, Status
                Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName DEVPKEY_Device_Service, DEVPKEY_Device_DriverInfPath -ErrorAction SilentlyContinue |
                    Select-Object KeyName, Data
            } | ConvertTo-Json -AsArray | Set-Content -LiteralPath (Join-Path $dir "$mode-attached-pnp.json") -Encoding utf8
            $drivers | Select-Object DeviceName, DeviceID, InfName, DriverVersion, DriverProviderName, IsSigned, Signer |
                ConvertTo-Json -AsArray | Set-Content -LiteralPath (Join-Path $dir "$mode-drivers.json") -Encoding utf8
        } catch {
            Write-Warning "PnP diagnostics unavailable: $_"
        }
        [IO.File]::WriteAllText($stop, '')
        if (-not $process.WaitForExit(30000)) {
            $process.Kill()
            $process.WaitForExit()
            throw "$mode bridge failed to exit after stop"
        }
        Get-Content -LiteralPath $stdout,$stderr | Write-Host
        if ($process.ExitCode -ne 0) { throw "$mode bridge exited with $($process.ExitCode)" }
        $process.Dispose()
    }
}
