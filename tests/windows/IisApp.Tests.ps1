# Installs a real ASP.NET Core application and a site of files as TYPE=iis, updates, breaks and removes them. Installs features
# of IIS and the .NET Hosting Bundle, and needs the .NET SDK. Run it on a machine for tests, such as a CI runner.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    . (Join-Path $repo 'windows\checks.ps1')
    . (Join-Path $PSScriptRoot 'guide.ps1')
    if (-not (Test-Administrator)) { throw 'These tests need administrator rights.' }
    # Before the features of IIS, which take some minutes. global.json below asks for the same version.
    $sdks = if (Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue) { @(dotnet --list-sdks) } else { @() }
    if (-not ($sdks -match '^10\.0\.')) { throw "These tests need the .NET 10 SDK, and this computer has $(if ($sdks) { $sdks -join ', ' } else { 'none' }). Install it with: winget install Microsoft.DotNet.SDK.10" }
    $exe = (Get-Process -Id $PID).Path
    $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    $root = Join-Path $env:ProgramFiles 'ptk iis'
    $work = Join-Path $env:TEMP 'ptk-iis-app'
    $null = New-Item -ItemType Directory $root, $work -Force
    $hostName = 'app.example.test'
    $script:appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"

    # PowerShell 7 hands this over to Windows PowerShell. The command is the one that install.ps1 prints when it is missing.
    powershell.exe -NoProfile -Command 'Install-WindowsFeature Web-Server, Web-Default-Doc, Web-Static-Content, Web-Http-Errors, Web-AppInit, Web-WebSockets, Web-Mgmt-Console | Out-Null'
    # For the sign-in of a visitor. Without the name in this list, Windows refuses one from the server itself.
    powershell.exe -NoProfile -Command 'Install-WindowsFeature Web-Windows-Auth | Out-Null'
    $script:lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0'
    $null = New-ItemProperty $lsa -Name BackConnectionHostNames -PropertyType MultiString -Value $hostName -Force
    $bundle = Join-Path $work 'dotnet-hosting.exe'
    curl.exe --fail --silent --show-error --location --retry 3 --output $bundle https://aka.ms/dotnet/10.0/dotnet-hosting-win.exe
    $signature = Get-AuthenticodeSignature $bundle
    if ("$($signature.Status)" -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike '*O=Microsoft Corporation*') { throw "$bundle is not signed by Microsoft" }
    $installer = Start-Process $bundle -ArgumentList '/install /quiet /norestart' -Wait -PassThru
    if (0, 3010 -notcontains $installer.ExitCode) { throw "The Hosting Bundle could not be installed: $($installer.ExitCode)" }
    $null = net.exe stop was /y
    $null = net.exe start w3svc

    $script:certificate = powershell.exe -NoProfile -Command "(New-SelfSignedCertificate -DnsName $hostName -CertStoreLocation Cert:\LocalMachine\My).Thumbprint"

    # It says which version it is, who it is, and where it can write. The build machine also has newer SDKs.
    Set-Content "$work\global.json" '{ "sdk": { "version": "10.0.100", "rollForward": "latestFeature" } }'
    Set-Content "$work\app.csproj" @'
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup><TargetFramework>net10.0</TargetFramework><Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>
</Project>
'@
    Set-Content "$work\Program.cs" @'
var app = WebApplication.CreateBuilder(args).Build();
var version = File.ReadAllText(Path.Combine(app.Environment.ContentRootPath, "version.txt")).Trim();
if (version == "1.2.0") throw new Exception("this version is broken");
app.MapGet("/", () => "version " + version);
app.MapGet("/health", () => "ok");
// IIS turns this 401 into a question for the Windows account.
app.MapGet("/visitor", (HttpContext context) => context.User.Identity?.IsAuthenticated == true ? Results.Text(context.User.Identity.Name) : Results.StatusCode(401));
app.MapGet("/who", (HttpRequest request) => {
    using var user = System.Security.Principal.WindowsIdentity.GetCurrent();
    return $"{user.User!.Value}|{Environment.GetEnvironmentVariable("SECRET_TEXT")}|{request.Scheme}";
});
app.MapGet("/write", () => string.Join("|", new[] { Environment.GetEnvironmentVariable("DATA_FOLDER")!, app.Environment.ContentRootPath }.Select(folder => {
    try { File.WriteAllText(Path.Combine(folder, "written"), "x"); return "writable"; } catch (UnauthorizedAccessException) { return "protected"; }
})));
app.Run();
'@
    # global.json counts for the folder in which dotnet is started.
    Push-Location $work
    try { dotnet publish app.csproj --configuration Release --output "$work\out" | ForEach-Object { Write-Host $_ } } finally { Pop-Location }
    if ($LASTEXITCODE) { throw 'The application could not be built.' }

    function Invoke-Toolkit([string[]]$Arguments, [int]$Code = 0) {
        $result = Invoke-Tool $exe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$repo\toolkit.ps1") + $Arguments)
        $result.Code | Should -Be $Code -Because "$Arguments`: $($result.Output) $($result.Error)"
        return $result.Output
    }
    # Asks this server for an address. With -Head, the answer is the status line and the headers.
    function Get-Page([string]$Url, [switch]$Head) {
        $name = ([uri]$Url).Host
        $options = @('--silent', '--insecure', '--noproxy', '*', '--max-time', '30', '--resolve', "${name}:80:127.0.0.1", '--resolve', "${name}:443:127.0.0.1")
        if ($Head) { $options += '--dump-header', '-', '--output', 'NUL' }
        return (Invoke-Tool "$env:SystemRoot\System32\curl.exe" ($options + $Url)).Output
    }
    function New-Release([string]$Folder, [string]$Version) {
        $null = New-Item -ItemType Directory "$Folder\releases\$Version" -Force
        Copy-Item "$work\out\*" "$Folder\releases\$Version" -Recurse -Force
        Set-Content "$Folder\releases\$Version\version.txt" $Version
    }
    # Who has a right on a path, by number
    function Get-Reader([string]$Path) { return (Get-Acl $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]).IdentityReference.Value | Sort-Object -Unique }
    function Get-Binding([string]$Name) { return Invoke-Tool "$env:SystemRoot\System32\netsh.exe" @('http', 'show', 'sslcert', "hostnameport=${Name}:443") }
}

AfterAll {
    if (Get-CimInstance Win32_UserAccount -Filter "Name='ptk-visitor' AND LocalAccount=TRUE") { $null = net.exe user ptk-visitor /delete }
    Remove-ItemProperty $lsa -Name BackConnectionHostNames -ErrorAction SilentlyContinue
    foreach ($name in 'ptk-site', 'ptk-files', 'ptk-foreign', 'ptk-second') {
        $null = Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$repo\windows\uninstall.ps1", '-Name', $name)
    }
    Remove-Item $root, $work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item "Cert:\LocalMachine\My\$certificate" -ErrorAction SilentlyContinue
}

Describe 'An ASP.NET Core application in IIS' {
    BeforeAll { $script:folder = "$root\ptk-site" }

    It 'answers over HTTPS, under an account of its own' {
        Invoke-Toolkit 'new', 'ptk-site', '-Site', 'releases\1.0.0', '-HostName', $hostName, '-Certificate', $certificate, '-Health', '/health', '-Data', 'data', '-Folder', $folder |
            Should -BeLike '*Copy the site to*'
        New-Release $folder '1.0.0'
        Add-Content "$folder\ptk-site.env" 'SECRET_TEXT=a "b" <c>=d'

        Invoke-Toolkit 'check', $folder | Should -BeLike '*All checks passed*'
        & $appcmd list site ptk-site | Should -BeNullOrEmpty
        # Below C:\Program Files, every user can read. The first installation ends that.
        Get-Reader "$folder\releases\1.0.0" | Should -Contain 'S-1-5-32-545'
        Invoke-Toolkit 'install', $folder | Should -BeLike "*Closing $folder`:*ptk-site is running at https://$hostName*"
        Get-Reader $folder | Should -Be 'S-1-5-18', 'S-1-5-32-544'
        Get-Reader "$folder\releases\1.0.0\app.dll" | Should -Be 'S-1-5-18', 'S-1-5-32-544', (Get-AccountSid 'IIS AppPool\ptk-site')

        Get-Page "https://$hostName/" | Should -Be 'version 1.0.0'
        Get-Page "https://$hostName/who" | Should -Be "$(Get-AccountSid 'IIS AppPool\ptk-site')|a `"b`" <c>=d|https"
        Get-Page "https://$hostName/write" | Should -Be 'writable|protected'
        $redirect = Get-Page "http://$hostName/path?a=b" -Head
        # Microsoft does not document which of these it is.
        $redirect | Should -Match '^HTTP/1.1 30[1278] '
        $redirect | Should -Match "Location: https://$hostName/path\?a=b"
        (Get-Binding $hostName).Output | Should -Match 'Legacy TLS[^\r\n]*: *Set'

        [System.IO.File]::ReadAllText("$(Get-InstallFolder 'ptk-site')\service.json") | Should -Not -BeLike '*<c>*'
        (Get-Acl "$(Get-InstallFolder 'ptk-site')\variables.env").GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]).IdentityReference.Value |
            Sort-Object | Should -Be 'S-1-5-18', 'S-1-5-32-544'
    }

    It 'goes back when the new version is broken' {
        foreach ($version in '1.1.0', '1.2.0') { New-Release $folder $version }
        $null = Invoke-Toolkit 'update', 'ptk-site', '1.1.0'
        Get-Page "https://$hostName/" | Should -Be 'version 1.1.0'
        # The secret changes together with the broken version. The old one has to come back.
        Set-Content "$folder\ptk-site.env" 'SECRET_TEXT=new'
        Invoke-Toolkit @('update', 'ptk-site', '1.2.0') 1 | Should -BeLike '*event log*this version is broken*Putting the previous version back*'
        Get-Content "$folder\service.conf" | Should -Contain 'SITE_FOLDER=./releases/1.1.0'
        Get-Page "https://$hostName/" | Should -Be 'version 1.1.0'
        Get-Page "https://$hostName/who" | Should -BeLike '*|a "b" <c>=d|https'
        Invoke-Toolkit @('update', 'ptk-site', '9.9.9') 2 | Should -BeLike '*releases\9.9.9 does not exist*'
        Invoke-Toolkit 'history', 'ptk-site' | Should -BeLike '*installed  ./releases/1.0.0*installed  ./releases/1.1.0*failed, the previous version is back  ./releases/1.2.0*'
    }

    It 'can be stopped, started and looked at' {
        Invoke-Toolkit 'stop', 'ptk-site' | Should -BeLike '*ptk-site is stopped*'
        Get-Page "https://$hostName/" -Head | Should -Match '^HTTP/\S+ 503'
        $null = Invoke-Toolkit @('status', 'ptk-site') 1
        Invoke-Toolkit 'start', 'ptk-site' | Should -BeLike '*ptk-site is running*'
        Invoke-Toolkit 'restart', 'ptk-site' | Should -BeLike '*ptk-site is running*'
        Invoke-Toolkit 'status', 'ptk-site' | Should -BeLike "*https://$hostName/health answers*"
        Invoke-Toolkit 'logs', 'ptk-site' | Should -BeLike '*this version is broken*'
        $null = Invoke-Toolkit 'install', 'ptk-site'
        $audit = Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$repo\toolkit.ps1", 'audit', 'ptk-site')
        foreach ($line in 'What is installed is what service.conf says', "https://$hostName/health answers", 'It runs as IIS AppPool\ptk-site', 'Ordinary users of this server cannot read the program', 'Its certificate is good until') {
            $audit.Output | Should -BeLike "*  ok    $line*" -Because $audit.Error
        }
    }

    It 'signs in a user who has no right on its folder, and keeps the folder of its log' {
        $password = "aZ9!$([Guid]::NewGuid().ToString('N').Substring(0, 10))" # net.exe asks a question above 14 characters
        $null = net.exe user ptk-visitor $password /add
        $null = & $appcmd set config ptk-site -section:system.webServer/security/authentication/windowsAuthentication /enabled:true /commit:apphost
        $null = New-Item -ItemType Directory "$folder\logs" -Force
        $null = & $appcmd set site ptk-site "/logFile.directory:$folder\logs"
        # Both are settings of the reader, and stay at an installation.
        $null = Invoke-Toolkit 'install', 'ptk-site'
        & $appcmd list site ptk-site /text:logFile.directory | Should -Be "$folder\logs"
        Get-Page "https://$hostName/visitor" -Head | Should -Match '^HTTP/\S+ 401'
        $answer = Invoke-Tool "$env:SystemRoot\System32\curl.exe" @('--silent', '--insecure', '--noproxy', '*', '--max-time', '30', '--http1.1', '--ntlm', '--user', "ptk-visitor:$password",
            '--resolve', "${hostName}:443:127.0.0.1", "https://$hostName/visitor")
        $answer.Output | Should -Be "$env:COMPUTERNAME\ptk-visitor"
        Get-Reader "$folder\releases\1.1.0\app.dll" | Should -Be 'S-1-5-18', 'S-1-5-32-544', (Get-AccountSid 'IIS AppPool\ptk-site')
    }

    It 'stays open when it is open after the first installation, and the audit prints the command' {
        $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
        Invoke-Toolkit 'install', 'ptk-site' | Should -Not -BeLike '*Closing *'
        $audit = Invoke-Toolkit @('audit', 'ptk-site') 1
        $audit | Should -BeLike '*FIX   Every user of this server can read the program: *'
        $commands = [regex]::Matches($audit, '(?m)^ +Run: (icacls "[^"]+ptk-site" /inheritance:r /remove:g [^\r\n]+)')
        $commands.Count | Should -Be 1
        $null = & ([scriptblock]::Create($commands[0].Groups[1].Value))
        Get-Reader $folder | Should -Be 'S-1-5-18', 'S-1-5-32-544'
        $null = Invoke-Toolkit 'restart', 'ptk-site'
        Get-Page "https://$hostName/" | Should -Be 'version 1.1.0'
    }

    It 'refuses a name and an address that belong to somebody else' {
        try {
            $null = & $appcmd add apppool /name:ptk-foreign
            $null = & $appcmd add site /name:ptk-foreign /bindings:http/*:80:foreign.example.test "/physicalPath:$env:SystemDrive\inetpub\wwwroot"
            foreach ($name in 'ptk-foreign', 'ptk-second') {
                $null = New-Item -ItemType Directory "$root\$name\site" -Force
                [System.IO.File]::WriteAllLines("$root\$name\service.conf", [string[]]("NAME=$name", 'TYPE=iis', 'SITE_FOLDER=./site', 'HOST_NAME=foreign.example.test'))
            }
            Invoke-Toolkit @('install', "$root\ptk-foreign") 2 | Should -BeLike '*this toolkit did not create it*'
            Invoke-Toolkit @('install', "$root\ptk-second") 2 | Should -BeLike '*answers for foreign.example.test already*'
            $null = Invoke-Toolkit 'uninstall', 'ptk-foreign'
            & $appcmd list site ptk-foreign | Should -Not -BeNullOrEmpty
            Test-Path (Get-InstallFolder 'ptk-foreign') | Should -BeFalse
        } finally {
            $null = & $appcmd delete site ptk-foreign
            $null = & $appcmd delete apppool ptk-foreign
        }
    }

    It 'leaves its data when it is removed, and nothing else' {
        Invoke-Toolkit 'uninstall', 'ptk-site' | Should -BeLike "*was removed*$folder\data*"
        & $appcmd list site ptk-site | Should -BeNullOrEmpty
        & $appcmd list apppool ptk-site | Should -BeNullOrEmpty
        (Get-Binding $hostName).Code | Should -Not -Be 0
        # A later application pool with this name would be the same account.
        $sid = Get-AccountSid 'IIS AppPool\ptk-site'
        foreach ($path in "$folder\data", "$folder\releases\1.0.0", "$folder\releases\1.1.0", "$folder\releases\1.2.0") {
            (Get-Acl $path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]).IdentityReference.Value | Should -Not -Contain $sid
        }
        [System.IO.File]::ReadAllText("$env:SystemRoot\System32\inetsrv\config\applicationHost.config") | Should -Not -Match 'ptk-site'
        Test-Path (Get-InstallFolder 'ptk-site') | Should -BeFalse
        Test-Path "$folder\data\written" | Should -BeTrue
        Test-Path "$folder\releases\1.1.0\app.dll" | Should -BeTrue
    }
}

Describe 'A site of files in IIS' {
    It 'is installed, and shows its files and nothing else' {
        $folder = "$root\ptk-files"
        $null = Invoke-Toolkit 'new', 'ptk-files', '-Site', 'releases\1.0.0', '-HostName', 'files.example.test', '-Health', 'none', '-Folder', $folder
        $null = New-Item -ItemType Directory "$folder\releases\1.0.0"
        Set-Content "$folder\releases\1.0.0\index.html" 'Hello!'
        Set-Content "$folder\releases\1.0.0\app.js" 'script'
        $output = Invoke-Toolkit 'install', $folder
        $output | Should -BeLike '*ptk-files is running at http://files.example.test*'
        # Everybody can see these files anyway.
        $output | Should -Not -BeLike '*Closing *'
        Get-Page 'http://files.example.test/' | Should -Be 'Hello!'
        Get-Page 'http://files.example.test/service.conf' -Head | Should -Match '^HTTP/1.1 404'
        Get-Page 'http://files.example.test/orders/17' -Head | Should -Match '^HTTP/1.1 404'

        # With the web.config of the guide, an address that is no file belongs to the application. Files and secrets stay what they were.
        $null = Copy-Item "$folder\releases\1.0.0" "$folder\releases\1.1.0" -Recurse
        Set-Content "$folder\releases\1.1.0\web.config" (Get-GuideBlock "$repo\docs\deploy\iis.md" 'xml').Text
        $null = Invoke-Toolkit 'update', 'ptk-files', '1.1.0'
        Get-Page 'http://files.example.test/orders/17?x=1' -Head | Should -Match '^HTTP/1.1 200 '
        Get-Page 'http://files.example.test/orders/17?x=1' | Should -Be 'Hello!'
        Get-Page 'http://files.example.test/app.js' | Should -Be 'script'
        foreach ($name in 'service.conf', 'ptk-files.env', 'web.config') { Get-Page "http://files.example.test/$name" | Should -Be 'Hello!' }
        Invoke-Toolkit @('audit', 'ptk-files') 1 | Should -BeLike '*FIX   HEALTH_URL is not set*FIX   It uses plain HTTP*'
        $null = Invoke-Toolkit 'uninstall', 'ptk-files'
        Test-Path "$folder\releases\1.0.0\index.html" | Should -BeTrue
    }
}
