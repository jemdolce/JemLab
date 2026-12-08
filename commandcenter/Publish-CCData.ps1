# Merges the collectors' JSON files into data.js and copies the page and data to WIN11-01 over PowerShell Direct.
# Runs on the host with the vault credential; WIN11-01 stores no credential.
# The target folder is restricted to SYSTEM, local Administrators and the viewer group, and publishing stops if the
# folder grants anyone else.
#   pwsh -NoProfile -File C:\JemLab\commandcenter\Publish-CCData.ps1
param(
    [string]$VMName = 'WIN11-01',
    [string]$Target = 'C:\ProgramData\JemLab\CommandCenter',
    [string]$ViewerGroup = 'JEMLABAD\RG-Helpdesk'
)
$ErrorActionPreference = 'Stop'
Import-Module C:\JemLab\scripts\JemLab.Vault.psm1 -Force
$root = $PSScriptRoot
$intervals = Get-Content "$root\config\intervals.json" -Raw

# Collector files are joined as text; re-parsing them would reformat their dates.
$sources = foreach ($name in ($intervals | ConvertFrom-Json).PSObject.Properties.Name) {
    $file = "$root\data\$name.json"
    $body = if (Test-Path $file) { (Get-Content $file -Raw).Trim() } else { '{"status":"unavailable","collectedUtc":null,"errors":["no data collected yet"],"data":null}' }
    '"{0}":{1}' -f $name, $body
}
$json = '{{"generatedUtc":"{0}","intervals":{1},"sources":{{{2}}}}}' -f (Get-Date).ToUniversalTime().ToString('o'), $intervals.Trim(), ($sources -join ',')
$stage = Join-Path $env:TEMP 'cc-publish'
New-Item -ItemType Directory -Path $stage -Force | Out-Null
[IO.File]::WriteAllText("$stage\data.js", "window.CC_DATA = $json;`n", (New-Object Text.UTF8Encoding $false))

$session = $null
try {
    $session = New-PSSession -VMName $VMName -Credential (Get-LabCredential 'JemLab-DomainAdmin')
    Invoke-Command -Session $session -ArgumentList $Target, $ViewerGroup {
        param($dir, $viewers)
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        icacls $dir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "${viewers}:(OI)(CI)RX" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls failed ($LASTEXITCODE)" }
        # /grant:r only replaces entries for the accounts named, so check that no other entry is left on the folder
        $allowed = 'S-1-5-18', 'S-1-5-32-544', (New-Object Security.Principal.NTAccount $viewers).Translate([Security.Principal.SecurityIdentifier]).Value
        $extra = @((Get-Acl $dir).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -notin $allowed })
        if ($extra) { throw "Unexpected permissions on ${dir}: $(($extra.IdentityReference.Value | Sort-Object -Unique) -join ', '). Remove them and publish again." }
    }
    foreach ($f in 'index.html', 'app.css', 'app.js') { Copy-Item -ToSession $session -Path "$root\web\$f" -Destination "$Target\$f" -Force }
    # Copy to a temporary name, then rename, so a page reload never reads a half-written file.
    Copy-Item -ToSession $session -Path "$stage\data.js" -Destination "$Target\data.js.tmp" -Force
    Invoke-Command -Session $session -ArgumentList $Target { param($dir) Move-Item "$dir\data.js.tmp" "$dir\data.js" -Force }
    '{0:HH:mm:ss} published {1} KB to {2}:{3}' -f (Get-Date), [int]((Get-Item "$stage\data.js").Length / 1KB), $VMName, $Target
} finally {
    if ($session) { Remove-PSSession $session }
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue    # staged data.js holds collected lab data
}
