# Tests a vaulted account:
#  1) credential validation against DC01
#  2) with -Client, LogonUser on that machine for logon types 2 (interactive) and 3 (network)
# (2) shows whether the client accepts the account for that logon type, including logon rights and restrictions.
# It is still not the same as signing in at the console.
param([Parameter(Mandatory)][string]$Sam, [string]$Client)
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$ErrorActionPreference = 'Stop'
$name = Get-LabSecretName $Sam
$cred = Get-LabCredential $name
"$Sam : directory authentication = $(Test-LabCredential $cred)"
if ($Client) {
    $admin = Get-LabCredential 'JemLab-DomainAdmin'
    try {
        Invoke-Command -VMName $Client -Credential $admin -ArgumentList $cred -ErrorAction Stop -ScriptBlock {
            param($c)
            Add-Type -Namespace Lab -Name Native -MemberDefinition @'
[DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
public static extern bool LogonUser(string user, string domain, string pass, int type, int provider, out System.IntPtr token);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);
'@
            $n = $c.GetNetworkCredential()
            foreach ($t in @(@(2, 'Interactive'), @(3, 'Network'))) {
                $h = [IntPtr]::Zero
                $ok = [Lab.Native]::LogonUser($n.UserName, $n.Domain, $n.Password, $t[0], 0, [ref]$h)
                $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
                if ($ok) { [void][Lab.Native]::CloseHandle($h) }
                "LogonUser type $($t[0]) ($($t[1])) on ${env:COMPUTERNAME}: " + $(if ($ok) { 'SUCCESS' } else { "FAILED (Win32 error $err; 1326=bad credentials, 1385=logon type not granted, 1327=restriction)" })
            }
            $n = $null
        }
    } catch { "LogonUser test on $Client FAILED to run: $($_.Exception.Message)" }
}
