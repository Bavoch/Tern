# Windows development loop. Build separately so a failed build never closes Tern.
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$dev = Join-Path $PSScriptRoot 'target\dev'
$marker = Join-Path $dev 'reload'
$exe = Join-Path $dev 'Tern.exe'
New-Item -ItemType Directory -Force -Path $dev | Out-Null
$lock = [IO.File]::Open("$dev\watch.lock", 'OpenOrCreate', 'ReadWrite', 'None')

function Get-TernInputs {
    $files = @(Get-ChildItem src,assets -File -Recurse)
    $files += Get-Item Cargo.toml,Cargo.lock,import.py,mihomo.exe
    ($files | ForEach-Object { "$($_.FullName):$($_.LastWriteTimeUtc.Ticks):$($_.Length)" }) -join '|'
}

try {
    if (Get-Process -Name Tern -ErrorAction SilentlyContinue) {
        throw 'Exit the existing Tern instance before starting dev.ps1.'
    }
    if (Test-Path $marker) { Remove-Item -LiteralPath $marker }
    $env:TERN_DEV_RELOAD = '1'
    $app = $null
    $last = ''
    while ($true) {
        if ($app -and $app.HasExited) { break }
        $inputs = Get-TernInputs
        if ($inputs -eq $last) {
            Start-Sleep -Milliseconds 500
            continue
        }
        Start-Sleep -Milliseconds 300
        $last = Get-TernInputs
        cargo build --locked --target-dir target
        if ($LASTEXITCODE -ne 0) {
            Write-Warning 'Build failed. Waiting for the next edit.'
            continue
        }
        if ($last -ne (Get-TernInputs)) { $last = ''; continue }
        if ($app) {
            if ($app.HasExited) { break }
            Write-Output 'Waiting for a safe reload (disconnect proxy and finish edits first).'
            New-Item -ItemType File -Path $marker | Out-Null
            $app.WaitForExit()
            if (Test-Path $marker) { break }
        }
        Copy-Item -LiteralPath 'target\debug\Tern.exe' -Destination $exe -Force
        if (!(Test-Path "$dev\mihomo.exe") -or
            (Get-Item mihomo.exe).LastWriteTimeUtc -ne (Get-Item "$dev\mihomo.exe").LastWriteTimeUtc) {
            Copy-Item -LiteralPath mihomo.exe -Destination $dev -Force
        }
        $app = Start-Process -FilePath $exe -WorkingDirectory $PSScriptRoot -PassThru
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 150
            $app.Refresh()
            if ($app.HasExited) {
                throw "Tern exited before the window was ready (exit code $($app.ExitCode))."
            }
            if ($app.MainWindowHandle -ne 0 -and $app.MainWindowTitle -eq 'Tern' -and $app.Responding) {
                Write-Output "Tern window ready PID $($app.Id) at $(Get-Date -Format HH:mm:ss)"
                break
            }
            if ($timer.Elapsed.TotalSeconds -ge 15) {
                Write-Warning "Tern PID $($app.Id) has no confirmed responsive window. Still watching for edits."
                break
            }
        } while ($true)
    }
} finally {
    $lock.Dispose()
}
