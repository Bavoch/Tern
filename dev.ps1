$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$dev = Join-Path $PSScriptRoot 'target\pandago\debug'
New-Item -ItemType Directory -Force -Path $dev | Out-Null
$lock = [IO.File]::Open("$dev\watch.lock", 'OpenOrCreate', 'ReadWrite', 'None')
try {
    if (Get-Process -Name Tern,TernPanelA,TernPanelB -ErrorAction SilentlyContinue) {
        throw 'Exit the existing Tern instance before starting dev.ps1.'
    }
    Copy-Item -LiteralPath 'mihomo.exe' -Destination $dev -Force
    cargo run --locked --bin Tern --target-dir target/pandago
    if ($LASTEXITCODE -ne 0) { throw "Tern exited with code $LASTEXITCODE" }
} finally {
    $lock.Dispose()
}
