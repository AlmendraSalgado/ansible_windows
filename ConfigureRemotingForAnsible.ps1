# Idempotent WinRM bootstrap for Ansible (safe for EC2 user-data).
$ErrorActionPreference = 'Stop'

# Enable WinRM / PS remoting
Enable-PSRemoting -Force

# Allow local accounts over WinRM (needed for non-built-in local admins)
New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
  -Name LocalAccountTokenFilterPolicy -Value 1 -PropertyType DWORD -Force | Out-Null

# HTTP listener firewall (5985)
if (-not (Get-NetFirewallRule -DisplayName 'Windows Remote Management (HTTP-In)' -ErrorAction SilentlyContinue)) {
  New-NetFirewallRule -Action Allow -Description 'WinRM HTTP' -Direction Inbound `
    -DisplayName 'Windows Remote Management (HTTP-In)' -LocalPort 5985 -Profile Any -Protocol TCP | Out-Null
}

# HTTPS listener (5986) with self-signed cert
$https = Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue |
  Where-Object { (Get-ChildItem "WSMan:\localhost\Listener\$($_.Name)" | Where-Object Name -eq Transport).Value -eq 'HTTPS' }

if (-not $https) {
  $cert = New-SelfSignedCertificate -CertStoreLocation 'Cert:\LocalMachine\My' `
    -DnsName $env:COMPUTERNAME -NotAfter (Get-Date).AddYears(2) `
    -Provider 'Microsoft Software Key Storage Provider' -Subject "CN=$env:COMPUTERNAME"
  New-WSManInstance -ResourceURI winrm/config/listener `
    -SelectorSet @{ Transport = 'HTTPS'; Address = '*' } `
    -ValueSet @{ CertificateThumbprint = $cert.Thumbprint; Enabled = $true } | Out-Null
}

if (-not (Get-NetFirewallRule -DisplayName 'Windows Remote Management (HTTPS-In)' -ErrorAction SilentlyContinue)) {
  New-NetFirewallRule -Action Allow -Description 'WinRM HTTPS' -Direction Inbound `
    -DisplayName 'Windows Remote Management (HTTPS-In)' -LocalPort 5986 -Profile Any -Protocol TCP | Out-Null
}

Set-Item -Path WSMan:\localhost\Service\AllowUnencrypted -Value $true -Force
Set-Item -Path WSMan:\localhost\Service\Auth\Basic -Value $true -Force
Set-Item -Path WSMan:\localhost\Service\Auth\Negotiate -Value $true -Force

Restart-Service WinRM -Force
