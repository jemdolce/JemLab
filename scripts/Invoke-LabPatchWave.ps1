# Patches VMs one at a time with Test-LabHealth.ps1 before the first and after each, and stops at the first failure.
# Default order: WIN11-01, DC02, then DC01 last (never both domain controllers at once; DC01 is the PDC emulator
# and time source). FS01 is not in the default order because it was patched on its own before the first wave.
# Include it with -Order.
# Also records Hyper-V resource metering for each VM. The "maximum RAM" figure is assigned memory, not demand.
#   pwsh -NoProfile -File C:\JemLab\scripts\Invoke-LabPatchWave.ps1 [-Order WIN11-01,DC02,DC01]
# Needs the vault credential, resource metering enabled on the VMs and C:\JemLab\logs. Log: C:\JemLab\logs\patch-wave-*.log
param([string[]]$Order = @('WIN11-01', 'DC02', 'DC01'))
$Order = @($Order | ForEach-Object { $_ -split ',' } | Where-Object { $_ })      # pwsh -File passes -Order A,B as one string
if ($PSVersionTable.PSEdition -ne 'Core') { & pwsh -NoProfile -File $PSCommandPath -Order ($Order -join ','); return }
$log = "C:\JemLab\logs\patch-wave-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Log([string]$m) { Write-Host $m; Add-Content -Path $log -Value $m }
function Gate([string]$after) {
    Log "`n--- Health gate after $after ($(Get-Date -Format s))"
    Start-Sleep -Seconds 90      # services, replication and Netlogon need time after a restart
    $o = & pwsh -NoProfile -File C:\JemLab\scripts\Test-LabHealth.ps1 2>&1 | Out-String -Width 250
    $sum = ($o -split "`n" | Where-Object { $_ -match '^SUMMARY' }) -join ''
    $failed = ($o -split "`n" | Where-Object { $_ -match '^FAILED' }) -join ''
    Log "$sum $failed"
    return ($sum -match 'SUMMARY: (\d+) of (\d+)' -and $Matches[1] -eq $Matches[2])
}
Log "Patch wave started $(Get-Date -Format s); order: $($Order -join ' -> ')"
if (-not (Gate 'start (baseline)')) { Log 'ABORT: the lab is not healthy before patching. Nothing was changed.'; return }
foreach ($vm in $Order) {
    Log "`n==== $vm ($(Get-Date -Format s))"
    Reset-VMResourceMetering -VMName $vm
    $args = @('-NoProfile', '-File', 'C:\JemLab\scripts\Invoke-LabPatchCycle.ps1', '-VMName', $vm)
    if ($vm -like 'DC0*') { $args += '-AllowDC' }
    $out = & pwsh @args 2>&1 | Out-String -Width 250
    ($out -split "`n" | Where-Object { $_ -match 'Update run state|Found:|Installed:|Before:|After:|ERROR|ABORT|Temporary NIC removed|Back online|Host RAM' }) | ForEach-Object { Log "  $($_.Trim())" }
    $m = Measure-VM -VMName $vm
    Log "  Peak during patching: maxRAM $($m.MaxRAM) MB, avgRAM $($m.AvgRAM) MB, avgCPU $($m.AvgCPU) MHz (metering window since start of this VM)"
    if ($out -match 'ERROR|ABORT') { Log "ABORT: $vm patch cycle reported an error. Later VMs were not touched."; break }
    if (-not (Gate $vm)) { Log "ABORT: health gate failed after $vm. Later VMs were not touched. Investigate before continuing."; break }
    if ($vm -like 'DC0*') {
        $r = Invoke-Command -VMName $vm -Credential (Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force -PassThru | ForEach-Object { Get-LabCredential 'JemLab-DomainAdmin' }) -ScriptBlock { repadmin /syncall /AdeP 2>&1 | Out-Null; (repadmin /replsummary | Select-String '\d+\s*/\s*\d+' | ForEach-Object { $_.ToString().Trim() -replace '\s+', ' ' }) -join ' | ' }
        Log "  Replication after ${vm}: $r"
    }
}
Log "`nPatch wave finished $(Get-Date -Format s). Log: $log"
