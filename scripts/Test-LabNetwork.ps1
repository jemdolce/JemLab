# JemLab Network Check (helpdesk tool for WIN11-01).
# For a computer name or IPv4 address: DNS resolution, ICMP reachability, and TCP 445 (SMB), 3389 (RDP) and 5985 (WinRM).
# It changes and saves nothing.
#   -Test <name>   prints the results in the console instead of opening the window
param([string]$Test)

function Test-TcpPort([string]$Target, [int]$Port, [int]$TimeoutMs = 1500) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Target, $Port)
        return ($task.Wait($TimeoutMs) -and $client.Connected)
    } catch { return $false }
    finally { $client.Close() }
}

function Invoke-NetCheck([string]$Name) {
    $lines = New-Object System.Collections.Generic.List[string]
    $Name = $Name.Trim()
    if (-not $Name) { return @('Type a computer name or IP address first.') }
    $lines.Add("Checking '$Name'")
    $lines.Add('')

    # DNS resolution
    $target = $Name
    $dnsOk = $true
    if ($Name -match '^\d{1,3}(\.\d{1,3}){3}$') {
        $ip = $null
        if (-not [System.Net.IPAddress]::TryParse($Name, [ref]$ip)) { $lines.Add("'$Name' is not a valid IPv4 address."); return $lines }
        $lines.Add('1. Name lookup: skipped, an IP address was given.')
    } else {
        try {
            $records = @(Resolve-DnsName -Name $Name -Type A -ErrorAction Stop | Where-Object { $_.Type -eq 'A' })
            if ($records.Count -eq 0) { throw 'no address record' }
            $target = $records[0].IPAddress
            $lines.Add("1. Name lookup: OK. $Name = $(($records.IPAddress) -join ', ')")
        } catch {
            $dnsOk = $false
            $lines.Add("1. Name lookup: FAILED. '$Name' could not be resolved. Check the spelling and this computer's DNS setting.")
        }
    }
    if (-not $dnsOk) {
        $lines.Add('')
        $lines.Add('Result: the name does not resolve, so the other checks were not run.')
        return $lines
    }

    # ICMP reachability
    $pingOk = [bool](Test-Connection -ComputerName $target -Count 2 -Quiet -ErrorAction SilentlyContinue)
    if ($pingOk) { $lines.Add("2. Ping: OK. $target answered.") }
    else         { $lines.Add("2. Ping: no answer from $target. It may be off, off the network, or blocking ping.") }

    # TCP ports
    $ports = @(
        @{ Port = 445;  What = 'file sharing (SMB)' },
        @{ Port = 3389; What = 'Remote Desktop' },
        @{ Port = 5985; What = 'Windows remote management' })
    $open = 0
    foreach ($p in $ports) {
        if (Test-TcpPort -Target $target -Port $p.Port) { $open++; $lines.Add("3. Port $($p.Port) ($($p.What)): open.") }
        else                                           { $lines.Add("3. Port $($p.Port) ($($p.What)): no answer.") }
    }

    $lines.Add('')
    if ($pingOk -or $open -gt 0) { $lines.Add('Result: the computer is reachable.') }
    else { $lines.Add('Result: the name resolves but nothing answers. Check that the computer is on and connected to the network.') }
    return $lines
}

if ($Test) { Invoke-NetCheck $Test | ForEach-Object { $_ }; return }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text            = 'Network Check'
$form.Size            = New-Object System.Drawing.Size(560, 420)
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox     = $false
$form.Font            = New-Object System.Drawing.Font('Segoe UI', 9)
$iconPath = 'C:\ProgramData\JemLab\HelpdeskTools\Icons\network-check.ico'
if (Test-Path $iconPath) { $form.Icon = New-Object System.Drawing.Icon($iconPath) }

function Add-Control($type, $text, $x, $y, $w, $h) {
    $c = New-Object "System.Windows.Forms.$type"
    $c.Text = $text
    $c.Location = New-Object System.Drawing.Point($x, $y)
    $c.Size = New-Object System.Drawing.Size($w, $h)
    $form.Controls.Add($c)
    return $c
}

$null    = Add-Control Label   'Computer name or IP address:' 15  15 300 20
$name    = Add-Control TextBox ''                              15  38 420 24
$check   = Add-Control Button  'Check'                        450  36  80 28
$results = Add-Control TextBox ''                              15  75 515 270
$exit    = Add-Control Button  'Exit'                         450 352  80 28
$results.Multiline  = $true
$results.ReadOnly   = $true
$results.ScrollBars = 'Vertical'
$results.Font       = New-Object System.Drawing.Font('Consolas', 9)

$check.Add_Click({
    $results.Text = 'Checking, please wait...'
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $form.Refresh()
    try { $results.Text = (Invoke-NetCheck $name.Text) -join "`r`n" }
    finally { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
})
$exit.Add_Click({ $form.Close() })
$form.AcceptButton = $check

[void]$form.ShowDialog()
