# Shows license status and OS build on DC01 and WIN11-01. Prompts for the domain Administrator password (3 tries).
New-Item -ItemType Directory -Path C:\JemLab\logs -Force | Out-Null
$log = "C:\JemLab\logs\license-check-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
function Get-ValidCredential([string]$UserName, [string]$Message, [string]$TestVM) {
    for ($i = 1; $i -le 3; $i++) {
        $c = Get-Credential -UserName $UserName -Message $Message
        try { Invoke-Command -VMName $TestVM -Credential $c -ErrorAction Stop -ScriptBlock { $true } | Out-Null; return $c }
        catch { Write-Host "Credential rejected (attempt $i of 3). Try again." -ForegroundColor Yellow }
    }
    throw 'Too many failed credential attempts.'
}
$cred = Get-ValidCredential 'JEMLABAD\Administrator' 'Domain Administrator' 'DC01'
foreach ($vm in 'DC01', 'WIN11-01') {
    $out = "`n=== $vm ==="
    try {
        $out += "`n" + (Invoke-Command -VMName $vm -Credential $cred -ErrorAction Stop -ScriptBlock {
            $os = Get-CimInstance Win32_OperatingSystem
            "OS: $($os.Caption)  Version: $($os.Version)  Build: $($os.BuildNumber)  Installed: $($os.InstallDate)  Now: $(Get-Date)"
            $p = Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | Where-Object { $_.Name -like 'Windows*' }
            foreach ($x in $p) {
                $status = @{0='Unlicensed';1='Licensed';2='OOB grace';3='OOT grace';4='Non-genuine grace';5='Notification';6='Extended grace'}[[int]$x.LicenseStatus]
                "Product: $($x.Name)"
                "Description: $($x.Description)"
                "LicenseStatus: $status"
                "GracePeriodRemaining (minutes): $($x.GracePeriodRemaining)  (~$([math]::Round($x.GracePeriodRemaining/1440,1)) days)"
                if ($x.LicenseStatus -eq 5) { "NotificationReason: 0x{0:X}" -f $x.LicenseStatusReason }
            }
            $slmgr = (cscript //nologo C:\Windows\System32\slmgr.vbs /xpr 2>&1) -join ' '
            "slmgr /xpr: $slmgr"
        } | Out-String).TrimEnd()
    } catch { $out += "`nFAILED: $($_.Exception.Message)" }
    Write-Host $out; Add-Content -Path $log -Value $out
}
Write-Host "`nLog saved: $log" -ForegroundColor Green
