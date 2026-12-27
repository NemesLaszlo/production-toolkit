# What several files with tests need. They load it with a dot in front, after windows\lib.ps1.
# $repo is the folder of the toolkit.

# Runs a script as a user would, in the edition of PowerShell that runs the tests. Returns its exit code, its output and its errors.
# Only run.ps1 always runs in Windows PowerShell.
function Invoke-Script([string]$File, [string[]]$Arguments) {
    return Invoke-Tool (Get-Process -Id $PID).Path (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $File) + $Arguments)
}
# The same for commands, which can pass on more than text.
function Invoke-Code([string]$Code) {
    return Invoke-Tool (Get-Process -Id $PID).Path @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $Code)
}
# Runs a script that has to end with this exit code, and returns its output.
function Invoke-Checked([string]$File, [string[]]$Arguments, [int]$Code = 0) {
    $result = Invoke-Script $File $Arguments
    $result.Code | Should -Be $Code -Because "$(Split-Path $File -Leaf) $Arguments`: $($result.Output) $($result.Error)"
    return $result.Output
}
function Read-File([string]$Path) { return [System.IO.File]::ReadAllText($Path) }
function Write-File([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text) }
# Asks until the answer is there, for at most this time.
function Wait-Answer([scriptblock]$Ask, [string]$Answer, [int]$Seconds = 60) {
    $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    while (($now = "$(& $Ask)") -notlike $Answer -and [DateTime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 500 }
    $now | Should -BeLike $Answer
}
# Some functions of a script, without running it. A dot in front of the call loads them.
function Get-ScriptFunction([string]$File, [string]$Name) {
    $script = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$null)
    $functions = $script.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | Where-Object Name -match $Name
    return [scriptblock]::Create(($functions | ForEach-Object { $_.Extent.Text }) -join "`n")
}

# The rights on a file or folder, or only those of one account. Accounts are numbers, because Windows translates their names.
function Get-Rule([string]$Path, [string]$Sid) {
    return (Get-Acl $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { -not $Sid -or $_.IdentityReference.Value -eq $Sid }
}
# Who has a right on a file or folder
function Get-Reader([string]$Path) { return (Get-Rule $Path).IdentityReference.Value | Sort-Object -Unique }
# Closes a folder that every user can read, with the command that the audit prints.
function Assert-ClosedByAudit([string]$Name) {
    $audit = Invoke-Checked "$repo\toolkit.ps1" @('audit', $Name) 1
    $audit | Should -BeLike '*FIX   Every user of this server can read the program: *'
    $commands = [regex]::Matches($audit, "(?m)^ +Run: (icacls `"[^`"]+$Name`" /inheritance:r /remove:g [^\r\n]+)")
    $commands.Count | Should -Be 1
    $null = & ([scriptblock]::Create($commands[0].Groups[1].Value))
}
function Get-MySid { return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

# Compiles a program with what every Windows brings along.
function New-Program([string]$Source, [string]$File) {
    $null = & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$File" /r:System.ServiceProcess.dll $Source
}
# Three versions of the program in app.cs, each in a folder of its own. 1.2.0 is broken.
function New-ProgramRelease([string]$Folder) {
    foreach ($version in '1.0.0', '1.1.0', '1.2.0') {
        $release = "$Folder\releases\$version"
        $null = New-Item -ItemType Directory $release -Force
        Set-Content "$release\version.txt" $version
        New-Program "$PSScriptRoot\app.cs" "$release\app.exe"
    }
}
function Assert-DotnetSdk {
    $sdks = if (Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue) { @(dotnet --list-sdks) } else { @() }
    if (-not ($sdks -match '^10\.0\.')) { throw "These tests need the .NET 10 SDK, and this computer has $(if ($sdks) { $sdks -join ', ' } else { 'none' }). Install it with: winget install Microsoft.DotNet.SDK.10" }
}
# Builds an ASP.NET Core application from its Program.cs.
function New-WebApp([string]$Folder, [string]$Name, [string]$Code, [string]$Output, [string[]]$Packages = @()) {
    # The build machine also has newer SDKs.
    Set-Content "$Folder\global.json" '{ "sdk": { "version": "10.0.100", "rollForward": "latestFeature" } }'
    Set-Content "$Folder\$Name.csproj" @"
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup><TargetFramework>net10.0</TargetFramework><Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>
  <ItemGroup>$($Packages | ForEach-Object { "<PackageReference Include=`"$_`" Version=`"10.0.*`" />" })</ItemGroup>
</Project>
"@
    Set-Content "$Folder\Program.cs" $Code
    # global.json counts for the folder in which dotnet is started.
    Push-Location $Folder
    try { dotnet publish "$Name.csproj" --configuration Release --output $Output | ForEach-Object { Write-Host $_ } } finally { Pop-Location }
    if ($LASTEXITCODE) { throw 'The application could not be built.' }
}

# A port that nobody uses, so that two versions of PowerShell can run the tests at the same time.
function Get-FreePort {
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}
# A web server that runs until its Listener is closed. Calls has the path of each request. $Status gets them, and returns the status of the answer.
function Start-WebServer([string]$Url, [scriptblock]$Status = { 200 }) {
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add($Url)
    $listener.Start()
    $calls = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $null = [powershell]::Create().AddScript({
            param($Listener, $Calls, $Status)
            $answer = [scriptblock]::Create($Status)
            while ($Listener.IsListening) {
                $context = $Listener.GetContext()
                $null = $Calls.Add($context.Request.RawUrl)
                $context.Response.StatusCode = & $answer $Calls
                $context.Response.Close()
            }
        }).AddArgument($listener).AddArgument($calls).AddArgument("$Status").BeginInvoke()
    return [pscustomobject]@{ Listener = $listener; Calls = $calls }
}
# Asks this server for an address. With -Head, the answer is the status line and the headers.
function Get-Page([string]$Url, [switch]$Head) {
    $name = ([uri]$Url).Host
    $options = @('--silent', '--insecure', '--noproxy', '*', '--max-time', '30', '--resolve', "${name}:80:127.0.0.1", '--resolve', "${name}:443:127.0.0.1")
    if ($Head) { $options += '--dump-header', '-', '--output', 'NUL' }
    return (Invoke-Tool "$env:SystemRoot\System32\curl.exe" ($options + $Url)).Output
}
# The same with the account of a user, as a browser in the network of a company does it. Not with curl.exe, which cannot use NTLM any more. In
# PowerShell 7, because .NET Framework cannot send a name to this server that DNS does not know. Without a credential, it is the account that runs the tests.
function Get-VisitorPage([string]$Url, [pscredential]$Credential) {
    $login = if ($Credential) { $Credential.GetNetworkCredential() } else { [Net.NetworkCredential]::new() }
    $code = @'
$ErrorActionPreference = 'Stop'
Add-Type @"
using System.Net; using System.Net.Http; using System.Net.Sockets;
public static class PtkBrowser {
    public static string Get(string url, string user, string password) {
        var handler = new SocketsHttpHandler { Credentials = user == "" ? CredentialCache.DefaultCredentials : new NetworkCredential(user, password) };
        handler.SslOptions.RemoteCertificateValidationCallback = delegate { return true; };
        handler.ConnectCallback = async (context, stop) => {
            var socket = new Socket(SocketType.Stream, ProtocolType.Tcp);
            await socket.ConnectAsync("127.0.0.1", context.DnsEndPoint.Port, stop);
            return new NetworkStream(socket, true);
        };
        using (var client = new HttpClient(handler)) { return client.GetStringAsync(url).GetAwaiter().GetResult(); }
    }
}
"@
[PtkBrowser]::Get($env:PTK_URL, "$env:PTK_USER", "$env:PTK_PASSWORD")
'@
    $result = Invoke-Tool 'pwsh.exe' @('-NoProfile', '-NonInteractive', '-Command', $code) @{ PTK_URL = $Url; PTK_USER = $login.UserName; PTK_PASSWORD = $login.Password }
    return "$($result.Output)$($result.Error)"
}
# Windows refuses a sign-in from the server itself with a name that is not its own. This allows one name, or none again.
function Set-OwnName([string]$Name) {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0'
    if ($Name) { $null = New-ItemProperty $key -Name BackConnectionHostNames -PropertyType MultiString -Value $Name -Force }
    else { Remove-ItemProperty $key -Name BackConnectionHostNames -ErrorAction SilentlyContinue }
}
# The certificate that Windows uses for a name. The exit code is 0 when there is one.
function Get-Binding([string]$Name) { return Invoke-Tool "$env:SystemRoot\System32\netsh.exe" @('http', 'show', 'sslcert', "hostnameport=${Name}:443") }
function Save-MicrosoftFile([string]$Url, [string]$File) {
    curl.exe --fail --silent --show-error --location --retry 3 --output $File $Url
    $signature = Get-AuthenticodeSignature $File
    if ("$($signature.Status)" -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike '*O=Microsoft Corporation*') { throw "$File is not signed by Microsoft" }
}
# key.pem, cert.pem and app.pfx: the same kind of certificate as in tests/reverse-proxy.sh, because Python has to accept it.
function New-ProxyCertificate([string]$Folder, [string]$Name, [string]$Secret) {
    $openssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $openssl) { throw 'These tests need openssl.exe, which comes with Git for Windows.' }
    Write-File "$Folder\openssl.cnf" "[req]`ndistinguished_name=n`nx509_extensions=e`nprompt=no`n[n]`nCN=$Name`n[e]`nsubjectAltName=DNS:$Name`nbasicConstraints=critical,CA:TRUE`nsubjectKeyIdentifier=hash`n"
    cmd.exe /c "`"$openssl`" req -x509 -newkey rsa:2048 -nodes -days 2 -config `"$Folder\openssl.cnf`" -keyout `"$Folder\key.pem`" -out `"$Folder\cert.pem`" 2>nul"
    $env:PTK_SECRET = $Secret
    & $openssl pkcs12 -export -inkey "$Folder\key.pem" -in "$Folder\cert.pem" -out "$Folder\app.pfx" -passout env:PTK_SECRET
    $env:PTK_SECRET = $null
}
# The checks that nginx and Apache pass
function Assert-Proxy([string]$Name, [string]$Certificate) {
    $python = (Get-Command python.exe).Source
    # Its own address and not 127.0.0.1, so that the address of the client is known
    $address = & $python -c 'import socket; print(socket.gethostbyname(socket.gethostname()))'
    $output = & $python "$repo\tests\reverse-proxy\check.py" $address $Name $Certificate
    $code = $LASTEXITCODE
    $output | ForEach-Object { Write-Host "  $_" }
    $code | Should -Be 0 -Because ($output -join "`n")
}
