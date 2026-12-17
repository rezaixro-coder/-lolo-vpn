# Prints the public half of the key that updates are signed with
# (core\internal\signing): the release's SHA256SUMS.txt, which the Windows
# app checks before it installs a new version, and lolo-vpn-tun.exe,
# which the installed TUN service checks before it replaces itself. The
# private key comes from LOLO_VPN_SIGNING_KEY (base64, CI's secret) or
# the file named by LOLO_VPN_SIGNING_KEY_FILE (a developer key); without
# one it prints nothing and warns: such a build takes no updates. The build
# scripts pass the result to the core and the TUN service
# (-X ...internal/signing.Key=...).
#Requires -Version 7
$ErrorActionPreference = 'Stop'

if (-not ($env:LOLO_VPN_SIGNING_KEY -or $env:LOLO_VPN_SIGNING_KEY_FILE)) {
    Write-Warning 'No signing key (LOLO_VPN_SIGNING_KEY or LOLO_VPN_SIGNING_KEY_FILE): this build takes no updates'
    return ''
}
Push-Location (Join-Path (Split-Path -Parent $PSScriptRoot) 'core')
try {
    $public = (go run ./tools/sign -public).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $public) { throw 'reading the signing key failed' }
    $public
} finally { Pop-Location }
