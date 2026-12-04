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
    $launch = [Diagnostics.ProcessStartInfo]::new($bridge)
    $launch.UseShellExecute = $false
    $launch.CreateNoWindow = $true
    $launch.RedirectStandardInput = $true
    $launch.RedirectStandardOutput = $true
    $launch.RedirectStandardError = $true
    $launch.WorkingDirectory = $dir
    if ($mode -eq 'phone') {
        $launch.ArgumentList.Add('start')
        $launch.ArgumentList.Add('--bind')
        $launch.ArgumentList.Add('127.0.0.1:65529')
    } else {
        $launch.ArgumentList.Add('tone')
    }
    $launch.ArgumentList.Add('--events-json')
    $launch.ArgumentList.Add('--stop-on-stdin-close')
    $process = [Diagnostics.Process]::Start($launch)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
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
        try {
            $process.StandardInput.Close()
            $finished = $process.WaitForExit(30000)
            if (!$finished) {
                $process.Kill()
                $process.WaitForExit()
            }
            foreach ($stream in 'stdout', 'stderr') {
                $content = if ($stream -eq 'stdout') { $stdout.GetAwaiter().GetResult() } else { $stderr.GetAwaiter().GetResult() }
                [IO.File]::WriteAllText((Join-Path $dir "$mode.$stream.txt"), $content)
                Write-Host $content
            }
            if (!$finished) { throw "$mode bridge failed to exit after stop" }
            if ($process.ExitCode -ne 0) { throw "$mode bridge exited with $($process.ExitCode)" }
        } finally {
            $process.Dispose()
        }
    }
}
