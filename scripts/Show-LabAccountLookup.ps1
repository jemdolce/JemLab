# JemLab Account Lookup (helpdesk tool for WIN11-01).
# Search for a user to see account details, lockout state on each domain controller and direct group memberships
# (not nested or primary-group membership). If the account is locked out, Unlock asks for confirmation and unlocks it.
# It runs with the signed-in account's rights and uses ADSI and System.DirectoryServices, so no admin tools are needed.
# It does not show or change passwords.
#   -Test <username>             prints the details in the console instead of opening the window
#   -Test <username> -Unlock     also unlocks a locked account, without asking for confirmation
#
# Credits (licence text in THIRD-PARTY-NOTICES.txt):
#  - Asking every domain controller about lockout state with a short timeout, the sAMAccountType filter, reading
#    IsAccountLocked from the account object and the userAccountControl option names are adapted from ADTools by
#    Rob Holme (MIT License, Copyright (c) 2020 Rob Holme), https://github.com/RobHolme/ADTools
#  - Reference for the window layout: Active Directory User Lookup Form by Tommy Maynard,
#    https://gist.github.com/tommymaynard/b833e7fa33dd76f2484b73db58a7d281
param([string]$Test, [switch]$Unlock)

Add-Type -AssemblyName System.DirectoryServices

function Get-LabDomain { [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain() }

# Escape typed text before it goes into an LDAP filter (RFC 4515).
function ConvertTo-LdapSafe([string]$Text) {
    $Text.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29').Replace([string][char]0, '\00')
}

# AD stores these as file time. 0 and Int64.MaxValue mean never.
function ConvertFrom-DirTime($Value, [string]$Never = 'Never') {
    if ($null -eq $Value) { return 'Not set' }
    $v = [int64]$Value
    if ($v -le 0 -or $v -eq [int64]::MaxValue) { return $Never }
    return [DateTime]::FromFileTimeUtc($v).ToLocalTime().ToString('g')
}

# userAccountControl flags shown to the user
$script:AccountOptions = [ordered]@{
    2        = 'Account disabled'
    32       = 'Password not required'
    64       = 'User cannot change password'
    65536    = 'Password never expires'
    262144   = 'Smart card required'
    524288   = 'Trusted for delegation'
    1048576  = 'Cannot be delegated'
    2097152  = 'DES encryption only'
    4194304  = 'Kerberos pre-authentication not required'
}

# One controller's view. badPwdCount and badPasswordTime are not replicated, so controllers can differ.
function Get-LabDcLockoutView([string]$Dc, [string]$NamingContext, [string]$Sam, [string]$PdcName, [int]$TimeoutSec = 3) {
    $view = [pscustomobject]@{ Dc = $Dc; IsPdc = ($Dc -ieq $PdcName); Reachable = $false; Locked = $false; BadCount = 0; LastBad = '' }
    try {
        $ds = New-Object System.DirectoryServices.DirectorySearcher([ADSI]"LDAP://$Dc/$NamingContext")
        $ds.Filter = "(&(sAMAccountType=805306368)(sAMAccountName=$(ConvertTo-LdapSafe $Sam)))"
        $ds.ClientTimeout = [TimeSpan]::FromSeconds($TimeoutSec)     # short wait for a controller that is off
        [void]$ds.PropertiesToLoad.AddRange([string[]]@('badPwdCount', 'badPasswordTime'))
        $hit = $ds.FindOne()
        if ($hit) {
            $view.Reachable = $true
            $view.Locked    = [bool]$hit.GetDirectoryEntry().psbase.InvokeGet('IsAccountLocked')
            $view.BadCount  = if ($hit.Properties['badpwdcount'].Count) { [int]$hit.Properties['badpwdcount'][0] } else { 0 }
            $view.LastBad   = if ($hit.Properties['badpasswordtime'].Count) { ConvertFrom-DirTime $hit.Properties['badpasswordtime'][0] 'None' } else { 'None' }
        }
    } catch { }
    return $view
}

# Finds one account and returns its details. Returns $null if there is no match.
function Get-LabAccountInfo([string]$Query) {
    $Query = $Query.Trim()
    if (-not $Query) { throw 'Type a username first.' }
    $domain = Get-LabDomain
    $pdc    = $domain.PdcRoleOwner.Name            # account lockout is processed on the PDC emulator, so use it for the main view
    $nc     = ([ADSI]"LDAP://$pdc/RootDSE").defaultNamingContext[0]
    $safe   = ConvertTo-LdapSafe $Query
    $ds = New-Object System.DirectoryServices.DirectorySearcher([ADSI]"LDAP://$pdc/$nc")
    $ds.Filter = "(&(sAMAccountType=805306368)(|(sAMAccountName=$safe)(userPrincipalName=$safe)(displayName=$safe)(mail=$safe)))"
    $ds.SizeLimit = 5
    [void]$ds.PropertiesToLoad.AddRange([string[]]@('displayName', 'sAMAccountName', 'userPrincipalName', 'department', 'title',
        'description', 'distinguishedName', 'memberOf', 'userAccountControl', 'lockoutTime', 'badPwdCount', 'badPasswordTime',
        'pwdLastSet', 'accountExpires', 'whenCreated', 'lastLogonTimestamp', 'msDS-UserPasswordExpiryTimeComputed'))
    $hits = $ds.FindAll()
    if ($hits.Count -eq 0) { return $null }
    $hit = $hits[0]; $p = $hit.Properties
    $get = { param($n) if ($p[$n].Count) { $p[$n][0] } else { $null } }

    $uac = [int](& $get 'userAccountControl')
    $pwdLastSet = [int64](& $get 'pwdLastSet')
    $expiry = if ($uac -band 0x10000) { 'Never (set not to expire)' }
              elseif ($pwdLastSet -eq 0) { 'Must change at next sign-in' }
              else { ConvertFrom-DirTime (& $get 'msDS-UserPasswordExpiryTimeComputed') }
    $options = @($script:AccountOptions.GetEnumerator() | Where-Object { $uac -band $_.Key } | ForEach-Object { $_.Value })
    # lockoutTime can stay set after a lockout has expired, so IsAccountLocked decides the current state
    $locked   = [bool]$hit.GetDirectoryEntry().psbase.InvokeGet('IsAccountLocked')
    $lockTime = [int64](& $get 'lockoutTime')
    $groups = @()
    foreach ($g in $p['memberOf']) { $groups += (($g -split ',')[0] -replace '^CN=', '') }
    $sam = & $get 'sAMAccountName'

    # lockout view from each domain controller (approach from ADTools)
    $views = @($domain.DomainControllers | ForEach-Object { Get-LabDcLockoutView $_.Name $nc $sam $pdc })

    [pscustomobject]@{
        DisplayName   = & $get 'displayName'
        Username      = $sam
        Principal     = & $get 'userPrincipalName'
        DeptTitle     = ((@((& $get 'department'), (& $get 'title')) | Where-Object { $_ }) -join ', ')
        Description   = & $get 'description'
        DN            = & $get 'distinguishedName'
        Enabled       = -not [bool]($uac -band 0x2)
        LockedOut     = $locked
        LockedSince   = if ($locked -and $lockTime -gt 0) { ConvertFrom-DirTime $lockTime } else { 'Not locked' }
        PwdLastSet    = if ($pwdLastSet -eq 0) { 'Not set (must change at next sign-in)' } else { ConvertFrom-DirTime $pwdLastSet }
        PwdExpires    = $expiry
        AcctExpires   = ConvertFrom-DirTime (& $get 'accountExpires')
        Options       = if ($options.Count) { $options -join '; ' } else { 'None' }
        Created       = if ($p['whencreated'].Count) { ([DateTime]$p['whencreated'][0]).ToLocalTime().ToString('g') } else { 'Unknown' }
        LastSignIn    = ConvertFrom-DirTime (& $get 'lastLogonTimestamp') 'Never'    # replicated, but can be up to about 14 days behind
        BadAttempts   = [int](& $get 'badPwdCount')
        LastBad       = ConvertFrom-DirTime (& $get 'badPasswordTime') 'None'
        Groups        = $groups | Sort-Object
        DcViews       = $views
        Server        = $pdc
        Matches       = $hits.Count
    }
}

function Format-LabAccountInfo($i) {
    $l = New-Object System.Collections.Generic.List[string]
    $l.Add(('{0,-24}: {1}' -f 'Display name', $i.DisplayName))
    $l.Add(('{0,-24}: {1}' -f 'Username', $i.Username))
    $l.Add(('{0,-24}: {1}' -f 'Sign-in name (UPN)', $i.Principal))
    $l.Add(('{0,-24}: {1}' -f 'Department, title', $i.DeptTitle))
    if ($i.Description) { $l.Add(('{0,-24}: {1}' -f 'Description', $i.Description)) }
    $l.Add(('{0,-24}: {1}' -f 'Account', $(if ($i.Enabled) { 'Enabled' } else { 'DISABLED' })))
    $l.Add(('{0,-24}: {1}' -f 'Account options', $i.Options))
    $l.Add(('{0,-24}: {1}' -f 'Locked out', $(if ($i.LockedOut) { 'YES' } else { 'No' })))
    $l.Add(('{0,-24}: {1}' -f 'Locked since', $i.LockedSince))
    $l.Add(('{0,-24}: {1}' -f 'Password last changed', $i.PwdLastSet))
    $l.Add(('{0,-24}: {1}' -f 'Password expires', $i.PwdExpires))
    $l.Add(('{0,-24}: {1}' -f 'Account expires', $i.AcctExpires))
    $l.Add(('{0,-24}: {1}' -f 'Created', $i.Created))
    $l.Add(('{0,-24}: {1}' -f 'Last sign-in (approx.)', $i.LastSignIn))
    return $l
}

function Format-LabDcViews($i) {
    foreach ($v in $i.DcViews) {
        $name = if ($v.IsPdc) { "$($v.Dc.Split('.')[0]) (PDC emulator)" } else { $v.Dc.Split('.')[0] }
        if (-not $v.Reachable) { '{0,-20} no answer' -f $name }
        else { '{0,-20} {1,-10} bad attempts {2}, last {3}' -f $name, $(if ($v.Locked) { 'LOCKED' } else { 'Not locked' }), $v.BadCount, $v.LastBad }
    }
}

# Setting IsAccountLocked to false clears lockoutTime, the attribute RG-Helpdesk is delegated to write.
function Unlock-LabAccount($i) {
    $entry = [ADSI]"LDAP://$($i.Server)/$($i.DN)"
    $entry.psbase.InvokeSet('IsAccountLocked', $false)
    $entry.CommitChanges()
}

# Console mode
if ($Test) {
    $info = Get-LabAccountInfo $Test
    if (-not $info) { "Failed: no account named '$Test' was found."; return }
    Format-LabAccountInfo $info | ForEach-Object { $_ }
    'Lockout by controller  :'
    Format-LabDcViews $info | ForEach-Object { '    ' + $_ }
    'Member of              : (' + $info.Groups.Count + ') ' + ($info.Groups -join '; ')
    'Searched controller    : ' + $info.Server
    if ($Unlock) {
        if (-not $info.LockedOut) { 'Unlock: the account is not locked out, nothing to do.' }
        else { try { Unlock-LabAccount $info; 'Unlock: done.' } catch { 'Unlock: FAILED. ' + $_.Exception.Message } }
    }
    return
}

# Window
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text            = 'Account Lookup'
$form.Size            = New-Object System.Drawing.Size(580, 670)
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox     = $false
$form.Font            = New-Object System.Drawing.Font('Segoe UI', 9)
$iconPath = 'C:\ProgramData\JemLab\HelpdeskTools\Icons\account-lookup.ico'
if (Test-Path $iconPath) { $form.Icon = New-Object System.Drawing.Icon($iconPath) }

function Add-Control($type, $text, $x, $y, $w, $h) {
    $c = New-Object "System.Windows.Forms.$type"
    $c.Text = $text
    $c.Location = New-Object System.Drawing.Point($x, $y)
    $c.Size = New-Object System.Drawing.Size($w, $h)
    $form.Controls.Add($c)
    return $c
}

$null      = Add-Control Label   'Username (or sign-in name, name, or email):' 15  15 330 20
$query     = Add-Control TextBox ''                                         15  38 440 24
$search    = Add-Control Button  'Search'                                  470  36  85 28
$banner    = Add-Control Label   ''                                         15  72 540 24
$details   = Add-Control TextBox ''                                         15 100 540 220
$dcLbl     = Add-Control Label   'Lockout by domain controller:'            15 326 300 20
$dcBox     = Add-Control TextBox ''                                         15 348 540  50
$groupsLbl = Add-Control Label   'Member of:'                               15 404 300 20
$groups    = Add-Control TextBox ''                                         15 426 540  85
$status    = Add-Control Label   ''                                         15 516 540 34
$unlockBtn = Add-Control Button  'Unlock account'                           15 565 130 30
$clear     = Add-Control Button  'Clear'                                   155 565  85 30
$exit      = Add-Control Button  'Exit'                                    470 565  85 30
$banner.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
foreach ($t in $details, $dcBox, $groups) { $t.Multiline = $true; $t.ReadOnly = $true; $t.ScrollBars = 'Vertical'; $t.Font = New-Object System.Drawing.Font('Consolas', 9) }
$unlockBtn.Enabled = $false
$script:current = $null

function Reset-View {
    $details.Text = ''; $dcBox.Text = ''; $groups.Text = ''; $banner.Text = ''; $status.Text = ''
    $groupsLbl.Text = 'Member of:'
    $status.ForeColor = [System.Drawing.Color]::Black
    $unlockBtn.Enabled = $false; $script:current = $null
}

function Show-Lookup {
    Reset-View
    if (-not $query.Text.Trim()) { $query.BackColor = [System.Drawing.Color]::MistyRose; $query.Focus(); return }
    $query.BackColor = [System.Drawing.Color]::White
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try { $info = Get-LabAccountInfo $query.Text }
    catch { $status.ForeColor = [System.Drawing.Color]::Firebrick; $status.Text = $_.Exception.Message; return }
    finally { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
    if (-not $info) {
        $status.ForeColor = [System.Drawing.Color]::Firebrick
        $status.Text = "Failed: no account named '$($query.Text.Trim())' was found. Check the spelling."
        return
    }
    $script:current = $info
    $details.Text   = (Format-LabAccountInfo $info) -join "`r`n"
    $dcBox.Text     = (Format-LabDcViews $info) -join "`r`n"
    $groups.Text    = ($info.Groups -join "`r`n")
    $groupsLbl.Text = "Member of ($($info.Groups.Count)):"
    if ($info.LockedOut)        { $banner.ForeColor = [System.Drawing.Color]::Firebrick;  $banner.Text = 'LOCKED OUT' }
    elseif (-not $info.Enabled) { $banner.ForeColor = [System.Drawing.Color]::DarkOrange; $banner.Text = 'DISABLED' }
    else                        { $banner.ForeColor = [System.Drawing.Color]::DarkGreen;  $banner.Text = 'Not locked out' }
    $unlockBtn.Enabled = $info.LockedOut
    $status.Text = if ($info.Matches -gt 1) { "Found $($info.Matches) matches; showing the first." } else { "Found '$($info.Username)'." }
}

$search.Add_Click({ Show-Lookup })
$clear.Add_Click({ $query.Text = ''; $query.BackColor = [System.Drawing.Color]::White; Reset-View; $query.Focus() })
$unlockBtn.Add_Click({
    if (-not $script:current) { return }
    $name = $script:current.Username
    # owner window set so the prompt opens in front
    $ask = [System.Windows.Forms.MessageBox]::Show($form, "Unlock the account '$name'?", 'Account Lookup', 'YesNo', 'Question')
    if ($ask -ne 'Yes') { return }
    $status.ForeColor = [System.Drawing.Color]::Black
    $status.Text = "Unlocking '$name'..."
    $status.Refresh()
    try {
        Unlock-LabAccount $script:current
        Show-Lookup
        $status.ForeColor = [System.Drawing.Color]::DarkGreen
        $status.Text = "Unlocked '$name'."
    } catch {
        $status.ForeColor = [System.Drawing.Color]::Firebrick
        $status.Text = "Could not unlock '$name'. You may not have permission for this account."
    }
})
$exit.Add_Click({ $form.Close() })
$form.AcceptButton = $search

[void]$form.ShowDialog()
