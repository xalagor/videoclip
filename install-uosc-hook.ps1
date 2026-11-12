param(
    [Parameter(Mandatory = $true)]
    [string]$UoscDirectory
)

$ErrorActionPreference = 'Stop'
$main = Join-Path $UoscDirectory 'main.lua'
$module = Join-Path $UoscDirectory 'uosc-videoclip.lua'
$sourceModule = Join-Path $PSScriptRoot 'uosc-videoclip.lua'
if (-not (Test-Path -LiteralPath $main)) { throw "uosc main.lua not found: $main" }
$contents = [IO.File]::ReadAllText($main)
if ($contents -notmatch "(?m)^local uosc_version = '5\.12\.0'\s*$") {
    throw 'Unsupported uosc version; this loader supports exactly 5.12.0. No files changed.'
}
if (-not (Test-Path -LiteralPath $sourceModule)) { throw "Extension module not found: $sourceModule" }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$moduleBackup = $null
if (Test-Path -LiteralPath $module) {
    $moduleBackup = "$module.videoclip-backup-$stamp"
    Copy-Item -LiteralPath $module -Destination $moduleBackup
}
Copy-Item -LiteralPath $sourceModule -Destination $module -Force
if ($contents -notmatch "(?m)^require\('uosc-videoclip'\)\s*$") {
    $backup = "$main.videoclip-backup-$stamp"
    Copy-Item -LiteralPath $main -Destination $backup
    [IO.File]::WriteAllText($main, $contents.TrimEnd() + "`r`n`r`n-- Videoclip native notifications (uosc 5.12.0)`r`nrequire('uosc-videoclip')`r`n", [Text.UTF8Encoding]::new($false))
    Write-Output "Hook installed. main.lua backup: $backup"
} else {
    Write-Output 'Existing hook retained; updated module deployed.'
}
if ($moduleBackup) { Write-Output "Previous module backup: $moduleBackup" }
Write-Output 'Restart mpv to load the extension; the running player was not restarted.'
