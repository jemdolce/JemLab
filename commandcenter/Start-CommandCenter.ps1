# Runs the collectors on their intervals and publishes after each round. Start it by hand on the host; Ctrl+C stops it.
# Collectors run one at a time so remote sessions don't overlap. With -Once, exits with code 1 if anything failed.
#   pwsh -NoProfile -File C:\JemLab\commandcenter\Start-CommandCenter.ps1 [-Once]
param([switch]$Once)
$intervals = Get-Content "$PSScriptRoot\config\intervals.json" -Raw | ConvertFrom-Json
$next = @{}
foreach ($p in $intervals.PSObject.Properties) { $next[$p.Name] = [datetime]::MinValue }
$failed = $false
do {
    $ran = $false
    foreach ($p in $intervals.PSObject.Properties) {
        if ((Get-Date) -lt $next[$p.Name]) { continue }
        & pwsh -NoProfile -File "$PSScriptRoot\Update-CCData.ps1" -Collector $p.Name | Out-Null   # read results are stored in each collector's JSON
        if ($LASTEXITCODE -ne 0) { $failed = $true; Write-Warning "Collector $($p.Name) failed (exit code $LASTEXITCODE). Its previous data is unchanged." }
        $next[$p.Name] = (Get-Date).AddSeconds([int]$p.Value)
        $ran = $true
    }
    if ($ran) {
        & pwsh -NoProfile -File "$PSScriptRoot\Publish-CCData.ps1"
        if ($LASTEXITCODE -ne 0) { $failed = $true; Write-Warning "Publish failed (exit code $LASTEXITCODE). The page still shows older data." }
    }
    if (-not $Once) { Start-Sleep -Seconds 5 }
} while (-not $Once)
if ($failed) { exit 1 }
