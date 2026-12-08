# Creates the AD forest and AD-integrated DNS on DC01 over PowerShell Direct (run from the Hyper-V host).
# Prompts for the guest Administrator credential and a DSRM password; the script does not write them to disk or logs.
# Stops before promotion if DC01 is already a domain controller or domain member.
param(
    [string]$VMName  = 'DC01',
    [string]$Domain  = 'ad.jemlab.test',
    [string]$NetBios = 'JEMLABAD',
    [string]$ExpectedIP = '192.168.77.10'
)
$ErrorActionPreference = 'Stop'

$localCred = Get-Credential -Message "$VMName guest local Administrator"
$dsrm  = Read-Host -AsSecureString 'Choose DSRM (Directory Services Restore Mode) password'
$dsrm2 = Read-Host -AsSecureString 'Confirm DSRM password'
$a = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($dsrm)
$b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($dsrm2)
$same = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($a) -ceq [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b)
[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($a); [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b)
if (-not $same) { throw 'DSRM passwords do not match.' }

Write-Host "`n== 1. Preflight ==" -ForegroundColor Cyan
$pf = Invoke-Command -VMName $VMName -Credential $localCred -ScriptBlock {
    $pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
               (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    [pscustomobject]@{
        Hostname = $env:COMPUTERNAME
        OS       = (Get-CimInstance Win32_OperatingSystem).Caption
        IPs      = @((Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias Ethernet).IPAddress)
        DNS      = @((Get-DnsClientServerAddress -AddressFamily IPv4 -InterfaceAlias Ethernet).ServerAddresses)
        FreeGB   = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
        Joined   = (Get-CimInstance Win32_ComputerSystem).PartOfDomain
        NTDS     = [bool](Get-Service NTDS -ErrorAction SilentlyContinue)
        Features = (Get-WindowsFeature AD-Domain-Services, DNS | ForEach-Object { "$($_.Name)=$($_.InstallState)" }) -join ', '
        Pending  = $pending
        ForestNameResolves = [bool](Resolve-DnsName $using:Domain -ErrorAction SilentlyContinue -QuickTimeout)
    }
}
$pf | Format-List | Out-String | Write-Host
if ($pf.Hostname -ne $VMName)       { throw "Hostname is $($pf.Hostname), expected $VMName" }
if ($pf.IPs -notcontains $ExpectedIP) { throw "IP $ExpectedIP not found on guest" }
if ($pf.FreeGB -lt 20)              { throw "Only $($pf.FreeGB) GB free" }
if ($pf.Pending)                    { throw 'Pending restart. Reboot the guest and re-run.' }
if ($pf.NTDS -or $pf.Joined)        { throw 'DC01 is already a DC/domain member. Not promoting; inspect manually.' }
if ($pf.ForestNameResolves)         { throw "$Domain already resolves in DNS: possible conflict." }
Write-Host 'Preflight OK.' -ForegroundColor Green

Write-Host "`n== 2. Install AD DS role + management tools ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $localCred -ScriptBlock {
    Install-WindowsFeature AD-Domain-Services -IncludeManagementTools | Select-Object Success, RestartNeeded, ExitCode | Format-List | Out-String
} | Write-Host

Write-Host "`n== 3. Promote to first DC of new forest $Domain (guest will restart) ==" -ForegroundColor Cyan
try {
    Invoke-Command -VMName $VMName -Credential $localCred -ScriptBlock {
        Import-Module ADDSDeployment
        Install-ADDSForest -DomainName $using:Domain -DomainNetbiosName $using:NetBios `
            -ForestMode WinThreshold -DomainMode WinThreshold -InstallDns:$true -CreateDnsDelegation:$false `
            -SafeModeAdministratorPassword $using:dsrm -NoRebootOnCompletion:$false -Force:$true
    } | Out-String | Write-Host
} catch {
    # The session is expected to drop when the guest restarts after promotion.
    Write-Host "Session ended: $($_.Exception.Message)" -ForegroundColor Yellow
}

Write-Host "`n== 4. Waiting for restart and AD readiness (up to 20 min) ==" -ForegroundColor Cyan
$domCred = [pscredential]::new("$NetBios\Administrator", $localCred.Password)   # after promotion the local Administrator password becomes the domain one
$deadline = (Get-Date).AddMinutes(20)
$ready = $false
Start-Sleep -Seconds 60
while ((Get-Date) -lt $deadline -and -not $ready) {
    try {
        $ready = Invoke-Command -VMName $VMName -Credential $domCred -ErrorAction Stop -ScriptBlock {
            (Get-Service NTDS, ADWS, DNS, Netlogon | Where-Object Status -ne 'Running').Count -eq 0 -and
            [bool](Get-ADDomain -ErrorAction SilentlyContinue)
        }
    } catch { }
    if (-not $ready) { Start-Sleep -Seconds 20 }
}
if (-not $ready) { throw 'AD did not become ready in time. Do NOT re-run forest creation; inspect DC01 manually.' }
Write-Host 'DC01 is up as a domain controller.' -ForegroundColor Green

Write-Host "`n== 5. Verification ==" -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $domCred -ScriptBlock {
    "--- Domain / Forest"
    Get-ADDomain | Select-Object DNSRoot, NetBIOSName, DomainMode, PDCEmulator, InfrastructureMaster | Format-List | Out-String
    Get-ADForest | Select-Object Name, ForestMode, SchemaMaster, DomainNamingMaster | Format-List | Out-String
    "--- Services"
    Get-Service NTDS, ADWS, DNS, Netlogon, KDC | Select-Object Name, Status | Format-Table | Out-String
    "--- SYSVOL / NETLOGON shares"
    Get-SmbShare | Where-Object Name -in 'SYSVOL', 'NETLOGON' | Select-Object Name, Path | Format-Table | Out-String
    "--- DNS zones"
    Get-DnsServerZone | Select-Object ZoneName, ZoneType, IsDsIntegrated | Format-Table | Out-String
    "--- Domain discovery"
    Resolve-DnsName ad.jemlab.test -Type A | Select-Object Name, IPAddress | Format-Table | Out-String
    Resolve-DnsName _ldap._tcp.dc._msdcs.ad.jemlab.test -Type SRV | Select-Object NameTarget, Port | Format-Table | Out-String
    nltest /dsgetdc:ad.jemlab.test 2>&1 | Out-String
    "--- dcdiag"
    dcdiag /q 2>&1 | Out-String
    "dcdiag exit code: $LASTEXITCODE (empty output above = all tests passed)"
} | Write-Host
Write-Host "`nDone. Review output above." -ForegroundColor Green
