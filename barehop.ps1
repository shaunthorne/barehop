#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$Upstream = 'https://raw.githubusercontent.com/bivlked/amneziawg-installer/v6.4.1'
$Key = Join-Path $HOME '.ssh/barehop_ed25519'
$Remote = '/root/barehop'
foreach ($name in 'ssh','scp','ssh-keygen') { Get-Command $name -ErrorAction Stop | Out-Null }

function IPv4([string]$Value) {
    if ($Value -notmatch '^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$') { throw "Invalid IPv4: $Value" }
    $ip = [ipaddress]::Parse($Value)
    if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { throw "IPv4 required" }
    $ip.ToString()
}
function IPNumber([string]$Value) {
    $b = ([ipaddress](IPv4 $Value)).GetAddressBytes()
    [uint64]$b[0]*16777216 + [uint64]$b[1]*65536 + [uint64]$b[2]*256 + [uint64]$b[3]
}
function Network([string]$Value) {
    if ($Value -notmatch '^([^/]+)/([0-9]{2})$') { throw "Expected IPv4 CIDR /16-/30: $Value" }
    $address = $Matches[1]; $prefix = [int]$Matches[2]
    if ($prefix -lt 16 -or $prefix -gt 30) { throw "Prefix must be /16-/30" }
    $n = IPNumber $address
    $size = [uint64][math]::Pow(2,32-$prefix)
    $start = $n - ($n % $size)
    if ($n -ne $start) { throw "Enter the network address (not host address): $Value" }
    $gateway = [ipaddress]::new([byte[]]@(
        [byte](($start+1 -shr 24) -band 255), [byte](($start+1 -shr 16) -band 255),
        [byte](($start+1 -shr 8) -band 255), [byte](($start+1) -band 255)
    ))
    @{ Cidr="$address/$prefix"; Start=$start; End=$start+$size-1; Gateway=$gateway.ToString() }
}
function PromptDefault([string]$Label,[string]$Default) {
    $value = Read-Host "$Label [$Default]"
    if ([string]::IsNullOrWhiteSpace($value)) { return $Default }
    $value.Trim()
}
$entry = IPv4 ((Read-Host 'ENTRY public IPv4').Trim())
$en = Network (PromptDefault 'ENTRY VPN network' '172.16.17.0/24')
$exit = IPv4 ((Read-Host 'EXIT public IPv4').Trim())
$ex = Network (PromptDefault 'EXIT VPN network' '172.16.61.0/24')
if ($entry -eq $exit) { throw 'Servers must differ' }
if ($en.Start -le $ex.End -and $ex.Start -le $en.End) { throw 'VPN networks overlap' }
foreach ($addr in $entry,$exit) {
    $n = IPNumber $addr
    if (($n -ge $en.Start -and $n -le $en.End) -or ($n -ge $ex.Start -and $n -le $ex.End)) { throw 'VPN network overlaps a server address' }
}
Write-Host "ENTRY $entry / $($en.Cidr) -> EXIT $exit / $($ex.Cidr)"
Write-Host 'Upstream changes kernel, firewall and IPv6 settings. Dedicated VPS only; keep provider console access.'
if ((Read-Host 'Deploy? [y/N]') -notmatch '^(y|yes)$') { return }

New-Item -ItemType Directory -Force (Split-Path $Key) | Out-Null
if (-not (Test-Path -LiteralPath $Key)) {
    if (Test-Path -LiteralPath "$Key.pub") { throw "Orphan public key: $Key.pub" }
    & ssh-keygen -q -t ed25519 -f $Key -N '' -C barehop
    if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed' }
}
$pub = & ssh-keygen -y -f $Key
if ($LASTEXITCODE -ne 0 -or $pub -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+(?: .*)?$') { throw 'Expected dedicated Ed25519 key' }
$pub = (($pub -split ' ')[0..1] -join ' ') + ' barehop'
$blob = ($pub -split ' ')[1]
$opts = @('-i',$Key,'-o','IdentitiesOnly=yes','-o','ConnectTimeout=10','-o','ServerAliveInterval=15','-o','ServerAliveCountMax=3','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes')
$trustOpts = @('-i',$Key,'-o','IdentitiesOnly=yes','-o','ConnectTimeout=10','-o','StrictHostKeyChecking=ask','-o','PreferredAuthentications=publickey','-o','PasswordAuthentication=no','-o','KbdInteractiveAuthentication=no')

function EnsureAccess([string]$Address) {
    Write-Host "[$Address] Verify any new host fingerprint against the provider console."
    & ssh @trustOpts "root@$Address" 'true'
    while ($true) {
        & ssh @opts "root@$Address" 'test "$(id -u)" = 0'
        if ($LASTEXITCODE -eq 0) { return }
        Write-Host "[$Address] Root key access not available. Check SSH errors/fingerprint first."
        Write-Host "Run on this VPS from its existing console or sudo account:"
        Write-Host "sudo install -d -m 700 /root/.ssh && sudo touch /root/.ssh/authorized_keys && (sudo grep -qF -- '$blob' /root/.ssh/authorized_keys || printf '%s\n' '$pub' | sudo tee -a /root/.ssh/authorized_keys >/dev/null) && sudo chmod 600 /root/.ssh/authorized_keys"
        Write-Host 'If root login is disabled, set PermitRootLogin prohibit-password and PubkeyAuthentication yes in effective sshd config; check includes/Match blocks.'
        Write-Host 'Validate and reload: sudo sshd -t && sudo systemctl reload ssh'
        if ((Read-Host 'Retry access? [y/N]') -notmatch '^(y|yes)$') { throw 'SSH access required' }
        & ssh @trustOpts "root@$Address" 'true'
    }
}
function Run([string]$Address,[string]$Command) {
    & ssh @opts "root@$Address" $Command
    if ($LASTEXITCODE -ne 0) { throw "[$Address] Remote command failed ($LASTEXITCODE)" }
}
function Upload([string]$Address,[string]$File) {
    & scp @opts "./$File" "root@$($Address):$Remote/$File"
    if ($LASTEXITCODE -ne 0) { throw "[$Address] Upload failed: $File" }
}
function BootId([string]$Address) {
    $id = & ssh @opts "root@$Address" 'cat /proc/sys/kernel/random/boot_id' 2>$null
    if ($LASTEXITCODE -eq 0 -and "$id" -match '^[0-9a-f-]{36}$') { return "$id" }
    return $null
}
function Download([string]$File,[string]$ExpectedBlob) {
    Invoke-WebRequest "$Upstream/$File" -OutFile $File
    $bytes = [IO.File]::ReadAllBytes((Join-Path (Get-Location) $File))
    $header = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)$([char]0)")
    $actual = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$bytes))).ToLowerInvariant()
    if ($actual -ne $ExpectedBlob) { throw "Upstream content changed: $File" }
}
function InstallNode([string]$Address,$Net) {
    Write-Host "[$Address] Installing upstream"
    Upload $Address 'install_amneziawg.sh'
    $command = "bash $Remote/install_amneziawg.sh --yes --no-reboot --disallow-ipv6 --route-all --subnet=$($Net.Cidr) --endpoint=$Address --ssh-port=22"
    for ($reboots=0; $reboots -le 5; $reboots++) {
        & ssh @opts "root@$Address" $command
        $rc = $LASTEXITCODE
        if ($rc -eq 0) {
            Run $Address "test ! -e /root/awg/setup_state && systemctl is-active --quiet awg-quick@awg0 && ip -4 -o addr show dev awg0 | grep -F ' $($Net.Gateway)/$($Net.Cidr.Split('/')[1]) ' && test -x /root/awg/manage_amneziawg.sh"
            return
        }
        if ($rc -ne 75) { throw "[$Address] Installer returned $rc. Inspect logs; rerun same inputs after resolving." }
        if ($reboots -eq 5) { throw "[$Address] Reboot limit exceeded" }
        $old = BootId $Address
        if (-not $old) { throw "[$Address] Cannot read boot ID" }
        Write-Host "[$Address] Reboot $($reboots+1)/5"
        & ssh @opts "root@$Address" 'systemctl reboot'
        $rebootRc = $LASTEXITCODE
        if ($rebootRc -notin 0,255) { throw "[$Address] Reboot command failed: $rebootRc" }
        $deadline = [datetime]::UtcNow.AddMinutes(5)
        do {
            Start-Sleep -Seconds 5
            $new = BootId $Address
            if ($new -and $new -ne $old) { break }
        } while ([datetime]::UtcNow -lt $deadline)
        if (-not $new -or $new -eq $old) { throw "[$Address] Reboot not confirmed" }
    }
}
foreach ($address in $entry,$exit) {
    EnsureAccess $address
    Run $address 'test -d /run/systemd/system && test -x /bin/bash && install -d -m 700 /root/barehop'
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ("barehop-"+[guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
Push-Location $temp
try {
    Download 'install_amneziawg.sh' '4d6c0acdcb7491300fb38340b58a71dc56bb502e'
    Download 'CASCADE.md' '7e25ade9d56e7409d3d0e5a721bb171089cd862b'
    $guide = Get-Content -Raw 'CASCADE.md'
    $fence = [string][char]96 * 3
    $blocks = [regex]::Matches($guide, "(?ms)^$($fence)bash\r?\n(.*?)^$fence")
    $routing = @($blocks | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_.Contains('# awg-routing.sh -') -and $_.Contains('CLIENT_SUBNET=') })
    if ($routing.Count -ne 1) { throw 'Cannot locate upstream routing script' }
    $routing = $routing[0] -replace '(?m)^CLIENT_SUBNET=.*$',"CLIENT_SUBNET=""$($en.Cidr)""" -replace '(?m)^AWG1_ENDPOINT=.*$',"AWG1_ENDPOINT=""$exit"""
    [IO.File]::WriteAllText((Join-Path $temp 'awg-routing.sh'),($routing -replace '\r\n',"`n"))
    $helper = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'cascade.sh'))
    [IO.File]::WriteAllText((Join-Path $temp 'cascade.sh'),($helper -replace '\r\n',"`n"))

    InstallNode $exit $ex
    InstallNode $entry $en

    $generation = 'if grep -q "^HeaderProtectionKey[[:space:]]*=" /etc/amnezia/amneziawg/awg0.conf; then echo 3.1; else echo 2.0; fi'
    $exitGen = & ssh @opts "root@$exit" $generation
    if ($LASTEXITCODE -ne 0) { throw 'Cannot determine exit protocol' }
    $entryGen = & ssh @opts "root@$entry" $generation
    if ($LASTEXITCODE -ne 0 -or "$exitGen" -ne "$entryGen") { throw 'Protocol generation mismatch; use compatible VPS installations' }

    Run $exit 'test -s /root/awg/barehop-entry.conf || bash /root/awg/manage_amneziawg.sh add barehop-entry'
    $config = & ssh @opts "root@$exit" 'cat /root/awg/barehop-entry.conf'
    if ($LASTEXITCODE -ne 0 -or -not ($config -match '^\[Peer\]$')) { throw 'Cannot obtain exit client config' }
    $config | & ssh @opts "root@$entry" 'umask 077; tr -d "\r" > /root/barehop/peer.conf'
    if ($LASTEXITCODE -ne 0) { throw 'Config transfer failed' }
    $config = $null
    Upload $entry 'cascade.sh'
    Upload $entry 'awg-routing.sh'
    Run $entry "bash $Remote/cascade.sh $exit $($ex.Gateway)"
    Write-Host 'Cascade configured; test with a real client before use.' -ForegroundColor Green
    Write-Host "Create client: ssh root@$entry 'bash /root/awg/manage_amneziawg.sh add my-client'"
} finally {
    Pop-Location
    Remove-Item -LiteralPath $temp -Recurse -Force
}
