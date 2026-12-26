<#
.SYNOPSIS
Puts IIS in front of one application, with HTTPS.

.DESCRIPTION
Run it as an administrator. It creates a site that holds nothing but the web.config from this folder. Run it again to
change a value or to use a new certificate. Every run writes web.config anew, so changes made by hand in the site are
lost: use the switches, or change the file in this folder. Other sites stay as they are, except for the settings of Application Request
Routing, which IIS only has once for the whole server.

Needs IIS with WebSockets, URL Rewrite and Application Request Routing, see docs/reverse-proxy.md.

.PARAMETER ServerName
The public host name, such as app.example.com.

.PARAMETER Upstream
Where the application listens, such as 127.0.0.1:8080.

.PARAMETER Thumbprint
The certificate in the store "Local Computer, Personal". This lists them: Get-ChildItem Cert:\LocalMachine\My

.PARAMETER Hsts
Browsers then refuse plain HTTP for this host for a year, also when HTTPS breaks. Use it when HTTPS has worked for some days.

.PARAMETER AllowFrames
For an application that other sites are meant to embed. Without it, they cannot show the application in a frame, unless the
application itself says something else.

.EXAMPLE
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint 1A2B...
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$')][string]$ServerName,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9.-]+:\d+$')][string]$Upstream,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{40}$')][string]$Thumbprint,
    [switch]$Hsts,
    [switch]$AllowFrames
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$AppCmd = Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe'
$Netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'
$Site = "proxy-$ServerName"
$Folder = Join-Path $env:SystemDrive "inetpub\$Site"

function Invoke-Checked([string]$File, [string[]]$Arguments) {
    $output = & $File $Arguments
    if ($LASTEXITCODE -ne 0) { throw "$File $($Arguments -join ' ') failed: $output" }
}

# ---- Checks
$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'This needs administrator rights.' }
if (-not (Test-Path $AppCmd)) { throw 'IIS is not installed. Run: Install-WindowsFeature Web-Server, Web-WebSockets, Web-Mgmt-Console' }
$modules = (& $AppCmd list config -section:system.webServer/globalModules) -join ''
foreach ($module in @{ RewriteModule = 'URL Rewrite'; ApplicationRequestRouting = 'Application Request Routing'; WebSocketModule = 'the feature Web-WebSockets' }.GetEnumerator()) {
    if ($modules -notlike "*`"$($module.Key)`"*") { throw "IIS lacks $($module.Value). See docs/reverse-proxy.md" }
}
$certificate = Get-Item "Cert:\LocalMachine\My\$Thumbprint" -ErrorAction SilentlyContinue
if (-not $certificate) { throw "There is no certificate $Thumbprint in Cert:\LocalMachine\My." }
if (-not $certificate.HasPrivateKey) { throw "The certificate $Thumbprint has no private key. Import the .pfx file, not the .cer file." }
if ($certificate.NotAfter -lt [DateTime]::Now) { throw "The certificate $Thumbprint ended on $($certificate.NotAfter)." }

# ---- The whole server
# IIS would add the address of the client to what the client sent. web.config replaces the header instead.
# The timeout is the longest silence, not the longest request.
Invoke-Checked $AppCmd @('set', 'config', '-section:system.webServer/proxy', '/enabled:True', '/preserveHostHeader:True',
    '/reverseRewriteHostInResponseHeaders:False', '/arrResponseHeader:False', '/xForwardedForHeaderName:', '/timeout:00:05:00', '/commit:apphost')
$allowed = (& $AppCmd list config -section:system.webServer/rewrite/allowedServerVariables) -join ''
foreach ($name in 'HTTP_X_FORWARDED_PROTO', 'HTTP_X_FORWARDED_HOST', 'HTTP_X_FORWARDED_FOR', 'HTTP_X_REAL_IP') {
    if ($allowed -notlike "*`"$name`"*") {
        Invoke-Checked $AppCmd @('set', 'config', '-section:system.webServer/rewrite/allowedServerVariables', "/+[name='$name']", '/commit:apphost')
    }
}

# ---- The site
$null = New-Item -ItemType Directory $Folder -Force
$text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'web.config'))
$config = New-Object System.Xml.XmlDocument
$config.PreserveWhitespace = $true
$config.LoadXml($text.Replace('__SERVER_NAME__', $ServerName).Replace('__UPSTREAM__', $Upstream))
if ($AllowFrames) {
    foreach ($rule in @($config.SelectNodes("//outboundRules/rule[match/@serverVariable='RESPONSE_X_Frame_Options']"))) { $null = $rule.ParentNode.RemoveChild($rule) }
}
# IIS refuses the whole file when a header is there twice, also when the other one is set for the whole server: remove it first.
if ($Hsts -and -not $config.SelectSingleNode("//customHeaders/add[@name='Strict-Transport-Security']")) {
    foreach ($element in 'remove', 'add') {
        $header = $config.CreateElement($element)
        $header.SetAttribute('name', 'Strict-Transport-Security')
        if ($element -eq 'add') { $header.SetAttribute('value', 'max-age=31536000') }
        $null = $config.SelectSingleNode('//customHeaders').AppendChild($header)
    }
}
$config.Save("$Folder\web.config")
if (-not (& $AppCmd list apppool "/name:$Site")) { Invoke-Checked $AppCmd @('add', 'apppool', "/name:$Site", '/managedRuntimeVersion:') }
if (-not (& $AppCmd list site "/name:$Site")) {
    Invoke-Checked $AppCmd @('add', 'site', "/name:$Site", "/physicalPath:$Folder", "/bindings:http/*:80:$ServerName,https/*:443:$ServerName")
}
Invoke-Checked $AppCmd @('set', 'app', "$Site/", "/applicationPool:$Site")
# 1: the certificate belongs to the name, so that several sites can share port 443 (SNI)
Invoke-Checked $AppCmd @('set', 'site', "/site.name:$Site", "/bindings.[protocol='https',bindingInformation='*:443:$ServerName'].sslFlags:1")

# Without TLS 1.0 and 1.1, whatever the rest of the server allows
# An update instead of delete and add: the old certificate stays when Windows does not accept the new one.
$null = & $Netsh http show sslcert "hostnameport=${ServerName}:443"
$action = if ($LASTEXITCODE -eq 0) { 'update' } else { 'add' }
Invoke-Checked $Netsh @('http', $action, 'sslcert', "hostnameport=${ServerName}:443", "certhash=$Thumbprint",
    'appid={4dc3e181-e14b-4a21-b022-59fc669b0914}', 'certstorename=MY', 'disablelegacytls=enable')

Write-Host "https://$ServerName now goes to http://$Upstream. The certificate ends on $($certificate.NotAfter.ToString('yyyy-MM-dd'))."
