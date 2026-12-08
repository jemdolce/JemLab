# Runs the live validation tests and writes a summary and an NUnit file to C:\JemLab\logs. Needs Pester 5.5 or later.
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabPester.ps1 [-Tag AD,Identity]
param([string[]]$Tag)
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath @(if ($Tag) { '-Tag'; ($Tag -join ',') }); return }
Import-Module Pester -MinimumVersion 5.5.0 -ErrorAction Stop
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
$cfg = New-PesterConfiguration
$cfg.Run.Path = 'C:\JemLab\tests\JemLab.Health.Tests.ps1'
$cfg.Run.PassThru = $true
$cfg.Output.Verbosity = 'Detailed'
$cfg.TestResult.Enabled = $true
$cfg.TestResult.OutputPath = "C:\JemLab\logs\pester-$ts.xml"
$cfg.TestResult.OutputFormat = 'NUnitXml'
if ($Tag) { $cfg.Filter.Tag = $Tag }
$r = Invoke-Pester -Configuration $cfg
$line = "PESTER SUMMARY: $($r.PassedCount) of $($r.TotalCount) tests passed, $($r.FailedCount) failed, $($r.SkippedCount) skipped"
Add-Content "C:\JemLab\logs\pester-$ts.log" $line
Write-Host $line
if ($r.FailedCount) { $r.Failed | ForEach-Object { Add-Content "C:\JemLab\logs\pester-$ts.log" "FAILED: $($_.ExpandedPath)"; Write-Host "FAILED: $($_.ExpandedPath)" } }
