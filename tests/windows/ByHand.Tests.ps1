# Follows docs/by-hand/iis.md, windows-service.md and go-live-windows.md from the first step to the last: it takes the commands out of the
# pages and runs them in one Windows PowerShell, as a reader would. It uses the names of the pages, installs features of IIS, the .NET
# Hosting Bundle, URL Rewrite and Application Request Routing, turns the firewall on, creates two accounts and a virtual disk, and needs the .NET 10 SDK, Node.js, Python and Git. Run it on a machine for tests, such as a CI runner.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    . (Join-Path $repo 'windows\checks.ps1')
    . (Join-Path $PSScriptRoot 'guide.ps1')
    if ($PSVersionTable.PSVersion.Major -ne 5) { throw 'The pages are written for Windows PowerShell. Run these tests with powershell.exe.' }
    if (-not (Test-Administrator)) { throw 'These tests need administrator rights.' }
    foreach ($path in (Join-Path $env:ProgramFiles 'my-app'), (Join-Path $env:ProgramFiles 'my-files'), 'C:\inetpub\proxy-app.example.com') { if (Test-Path $path) { throw "$path exists already. These tests would delete it." } }
    foreach ($name in 'my-app', 'ptk-visitor') { if (Get-LocalUser $name -ErrorAction SilentlyContinue) { throw "There is an account $name already. These tests would delete it." } }
    if (Get-Service my-app -ErrorAction SilentlyContinue) { throw 'There is a service my-app already. These tests would delete it.' }
    if (Get-ScheduledTask -TaskPath '\' -TaskName 'my-app*' -ErrorAction SilentlyContinue) { throw 'There is a task my-app already. These tests would delete it.' }
    $script:appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
    if (Test-Path $appcmd) {
        foreach ($name in 'my-app', 'my-files', 'proxy-app.example.com') {
            foreach ($kind in 'site', 'apppool') { if (& $appcmd list $kind "/name:$name") { throw "There is a $kind $name in IIS already. These tests would delete it." } }
        }
    }
    $null = netsh.exe http show sslcert hostnameport=app.example.com:443
    if ($LASTEXITCODE -eq 0) { throw 'There is a certificate for app.example.com:443 already. These tests would delete it.' }

    $work = Join-Path $env:TEMP 'ptk-by-hand'
    $share = Join-Path $work 'share'
    $toolkit = Join-Path $work 'toolkit'
    $script:guide = ''
    $null = New-Item -ItemType Directory $share, $toolkit -Force
    # What the reader gets with Git
    Copy-Item "$repo\by-hand", "$repo\windows", "$repo\reverse-proxy", "$repo\toolkit.ps1" $toolkit -Recurse -Force
    # The second disk of the pages: a new one in a file, which is as open as every new disk.
    $script:vhd = Join-Path $work 'disk.vhdx'
    $used = @([System.IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name[0] })
    $script:disk = "$([char[]](90..70) | Where-Object { $used -notcontains $_ } | Select-Object -First 1):"
    function Invoke-DiskPart([string[]]$Lines) {
        Set-Content "$work\diskpart.txt" $Lines
        $result = Invoke-Tool "$env:SystemRoot\System32\diskpart.exe" @('/s', "$work\diskpart.txt")
        if ($result.Code) { throw "diskpart: $($result.Output)" }
    }
    Invoke-DiskPart "create vdisk file=`"$vhd`" maximum=1000 type=expandable", "select vdisk file=`"$vhd`"", 'attach vdisk', 'create partition primary', 'format fs=ntfs quick', "assign letter=$($disk[0])"
    $script:app = "$disk\Apps\my-app"

    # Another user of the server, who is in no group and has no right of their own. The answer is what the file holds, or "closed".
    $visitorPassword = "aZ9!$([Guid]::NewGuid())"
    $null = New-LocalUser ptk-visitor -Password (New-Object Net.NetworkCredential '', $visitorPassword).SecurePassword
    Add-Type -TypeDefinition @'
using System; using System.ComponentModel; using System.IO; using System.Runtime.InteropServices; using System.Security.Principal;
public static class PtkVisitor {
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
    public static string Read(string password, string path) {
        IntPtr token;
        if (!LogonUser("ptk-visitor", ".", password, 3, 0, out token)) throw new Win32Exception(); // 3: over the network
        using (var identity = new WindowsIdentity(token)) using (identity.Impersonate()) {
            try { return File.ReadAllText(path).Trim(); } catch (UnauthorizedAccessException) { return "closed"; }
        }
    }
}
'@
    function Read-AsVisitor([string]$Path) { return [PtkVisitor]::Read($visitorPassword, $Path) }
    $script:clone = 'The test has copied the folder, because GitHub does not have this version yet.'
    # The answer to every question of the pages. It has what breaks when a command puts it together carelessly.
    $secret = 'a "b" <c>=d %x&'

    # One window of PowerShell that stays open, with the values of this test in the place of those that only a reader has.
    function Open-Window([string]$Guide, [System.Collections.IDictionary]$Values) {
        $script:values = $Values
        $values['C:\Program Files\ToolkitScripts'] = $toolkit
        $values['C:\Temp'] = $work
        if (-not $values.Contains('D:\Apps')) { $values['D:\Apps'] = "$disk\Apps" }
        # A second window for the same page goes on with what the first one has done.
        if ($Guide -ne $script:guide) { $script:done = @{} }
        $script:guide = $Guide
        $script:blocks = @(Get-GuideBlock (Join-Path $repo "docs\by-hand\$Guide"))
        $script:window = [powershell]::Create()
        $null = $window.AddScript({
                param($Folder, $Answer)
                Set-Location $Folder
                $ProgressPreference = 'SilentlyContinue'
                # Nobody is there to type.
                Set-Item function:Read-Host { return $Answer }
            }, $false).AddArgument($work).AddArgument((New-Object Net.NetworkCredential '', $secret).SecurePassword).Invoke()
        $window.HadErrors | Should -BeFalse
    }
    # Runs the blocks below a heading, or some of them, and returns what they print. An error ends the test. -MayFail is for a command
    # that has to be tried again, and for one that prints the errors of others.
    function Invoke-Step([string]$Heading, [int[]]$Number, [switch]$MayFail) {
        $steps = @($blocks | Where-Object { $_.Heading -ceq $Heading -and (-not $Number -or $Number -contains $_.Number) })
        if (-not $steps) { throw "The page has no commands below '$Heading' $Number" }
        $all = foreach ($step in $steps) {
            $done[$step.Name] = $true
            $text = $step.Text
            foreach ($key in $values.Keys) { $text = $text.Replace($key, $values[$key]) }
            $window.Commands.Clear()
            $window.Streams.ClearStreams()
            $output = ($window.AddScript($text, $false).AddCommand('Out-String').AddParameter('Width', 500).Invoke()) -join ''
            # What the scripts say with Write-Host
            $output += ($window.Streams.Information | ForEach-Object { "$_" }) -join "`n"
            # Programs also write their progress there. What they say about a failure is found in the output.
            $errors = @($window.Streams.Error | Where-Object { $_.FullyQualifiedErrorId -notlike 'NativeCommandError*' })
            Write-Host "---- $($step.Name)`n$output"
            if (-not $MayFail) {
                $errors -join "`n" | Should -BeNullOrEmpty -Because "$($step.Name), line $($step.Line): $text"
                $output | Should -Not -Match '(?m)^ERROR|FAILED \d|Failed processing [1-9]| failed, Error' -Because "$($step.Name), line $($step.Line): $text"
            }
            $output
        }
        return $all -join "`n"
    }
    # The exit code of the last script or program in the window
    function Get-ExitCode { return $window.Runspace.SessionStateProxy.GetVariable('LASTEXITCODE') }
    # Asks until the answer is there, for at most a minute.
    function Wait-Answer([scriptblock]$Ask, [string]$Answer) {
        $end = [DateTime]::UtcNow.AddSeconds(60)
        while (($now = "$(& $Ask)") -notlike $Answer -and [DateTime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 500 }
        $now | Should -BeLike $Answer
    }
    # Every command of the page was run, or has a reason here.
    function Assert-Complete([hashtable]$Reasons) {
        foreach ($name in $Reasons.Keys) {
            Write-Host "Not run: $name. $($Reasons[$name])"
            $blocks.Name | Should -Contain $name
            $done.ContainsKey($name) | Should -BeFalse
        }
        $blocks.Name | Where-Object { -not $done.ContainsKey($_) -and -not $Reasons.ContainsKey($_) } | Should -BeNullOrEmpty
    }
    function Set-Release([string]$From, [string]$Version) {
        Remove-Item "$work\publish" -Recurse -Force -ErrorAction SilentlyContinue
        Copy-Item "$work\$From" "$work\publish" -Recurse
        Set-Content "$work\publish\version.txt" $Version
    }
    function Assert-Backup {
        # Fourteen old ones, so that the next one makes one too many.
        Remove-Item "$share\*"
        foreach ($day in 10..23) { Set-Content "$share\2020-01-$day-033000.zip" '' }
        $null = Invoke-Step $backup 1
        Get-ExitCode | Should -Be 0
        (Get-ChildItem $share).Count | Should -Be 14
        Test-Path "$share\2020-01-10-033000.zip" | Should -BeFalse
        # The task again, as the system. A second time changes nothing.
        foreach ($i in 1, 2) { $null = Invoke-Step $backup 2 }
        Invoke-Step $backup 3 | Should -Match 'LastTaskResult\s*: 0'
        (Get-ChildItem $share).Count | Should -Be 14
        Test-Path "$share\2020-01-11-033000.zip" | Should -BeFalse
        $null = Invoke-Step $backup 4
        Get-ChildItem "$env:TEMP\restored\data" | Should -Not -BeNullOrEmpty
        Remove-Item "$env:TEMP\restored" -Recurse
    }
    # The .pfx file of the company. The certificate itself is only in the store after the reader has imported it.
    function New-Certificate {
        $new = New-SelfSignedCertificate -DnsName app.example.com -CertStoreLocation Cert:\LocalMachine\My
        $null = Export-PfxCertificate -Cert $new -FilePath "$work\app.pfx" -Password (New-Object Net.NetworkCredential '', $secret).SecurePassword -Force
        Remove-Item "Cert:\LocalMachine\My\$($new.Thumbprint)" -DeleteKey
        return $new.Thumbprint
    }
    # Windows knows the account of a new pool a moment later. A reader is never that fast.
    function Wait-Account([string]$Name) {
        Wait-Answer { try { (New-Object Security.Principal.NTAccount $Name).Translate([Security.Principal.SecurityIdentifier]).Value } catch { "$_" } } 'S-1-5-82-*'
    }
    # curl.exe and production-check.ps1 ask Windows whom to trust, and nobody else has signed the certificates of these tests.
    function Add-Trust([string]$Thumbprint) {
        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store 'Root', 'LocalMachine'
        $store.Open('ReadWrite')
        # Without the private key
        try { $store.Add((New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (, (Get-Item "Cert:\LocalMachine\My\$Thumbprint").RawData))) } finally { $store.Close() }
    }
    function Remove-Trust([string]$Thumbprint) { Remove-Item "Cert:\LocalMachine\Root\$Thumbprint" -ErrorAction SilentlyContinue }
    # What production-check.ps1 prints. Its exit code also depends on this server, so it only has to come to its end.
    function Invoke-Check([string[]]$Arguments) {
        $result = Invoke-Tool $PowerShellExe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$toolkit\by-hand\windows\production-check.ps1") + $Arguments)
        Write-Host $result.Output
        $result.Error | Should -BeNullOrEmpty
        $result.Code | Should -BeIn 0, 1
        return $result.Output
    }
    function Get-Rule([string]$Path, [string]$Sid) {
        return (Get-Acl $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -eq $Sid }
    }
    # Only administrators, the system and the named accounts, and an administrator owns it.
    function Assert-Closed([string[]]$Paths, [string[]]$Accounts) {
        foreach ($path in $Paths) {
            $sids = (Get-Acl $path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique
            $sids | Where-Object { @('S-1-5-18', 'S-1-5-32-544') + $Accounts -notcontains $_ } | Should -BeNullOrEmpty -Because $path
            $owner = (Get-Acl $path).GetOwner([Security.Principal.SecurityIdentifier]).Value
            $owner | Should -BeIn 'S-1-5-32-544', ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) -Because $path
        }
    }
    # Opens the folder as it would be below C:\Program Files, and closes it again with the commands that the check prints.
    function Assert-ClosedByCheck([string[]]$Arguments) {
        $file = "$app\releases\1.0.0\version.txt"
        Read-AsVisitor "$env:SystemRoot\win.ini" | Should -Not -Be 'closed'
        Read-AsVisitor $file | Should -Be 'closed'
        $null = icacls.exe $app /grant '*S-1-5-32-545:(OI)(CI)RX'
        Read-AsVisitor $file | Should -Be '1.0.0'
        $output = Invoke-Check $Arguments
        $output | Should -BeLike '*FIX   Every user of this server can read the program: *'
        $commands = [regex]::Matches($output, '(?m)^ +Run: (icacls "[^\r\n]+)')
        $commands.Count | Should -Be 1
        foreach ($command in $commands) { & ([scriptblock]::Create($command.Groups[1].Value)) | ForEach-Object { Write-Host $_ } }
        Read-AsVisitor $file | Should -Be 'closed'
        Invoke-Check $Arguments | Should -BeLike "*ok    Ordinary users of this server cannot read the program*This server*% of the disk $env:SystemDrive is free*% of the disk $disk is free*"
    }
}

AfterAll {
    Remove-LocalUser ptk-visitor -ErrorAction SilentlyContinue
    if ($vhd -and (Test-Path $vhd)) { try { Invoke-DiskPart "select vdisk file=`"$vhd`"", 'detach vdisk' } catch { Write-Host "$_" } }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'IIS by hand' {
    BeforeAll {
        $sdks = if (Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue) { @(dotnet --list-sdks) } else { @() }
        if (-not ($sdks -match '^10\.0\.')) { throw "These tests need the .NET 10 SDK, and this computer has $(if ($sdks) { $sdks -join ', ' } else { 'none' }). Install it with: winget install Microsoft.DotNet.SDK.10" }
        $script:backup = '12 A backup every night'
        Open-Window 'iis.md' ([ordered]@{
                # There is no second server. The task writes into a folder.
                '\\backup.example.com\my-app' = $share
                # The certificate of this test is its own, and nobody trusts it.
                '--resolve' = '--insecure --resolve'
            })

        # It says which version it is, who it is, what it was told, and where it can write.
        $null = New-Item -ItemType Directory "$work\source", "$work\files" -Force
        Set-Content "$work\source\global.json" '{ "sdk": { "version": "10.0.100", "rollForward": "latestFeature" } }'
        Set-Content "$work\source\MyApp.csproj" @'
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup><TargetFramework>net10.0</TargetFramework><Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>
</Project>
'@
        Set-Content "$work\source\Program.cs" @'
var app = WebApplication.CreateBuilder(args).Build();
var version = File.ReadAllText(Path.Combine(app.Environment.ContentRootPath, "version.txt")).Trim();
if (version == "broken") throw new Exception("this version is broken");
app.MapGet("/health", () => "version " + version);
app.MapGet("/who", (IConfiguration settings) => {
    using var user = System.Security.Principal.WindowsIdentity.GetCurrent();
    return $"{user.User!.Value}|{settings.GetConnectionString("Default")}";
});
app.MapGet("/write", (IConfiguration settings) => string.Join("|", new[] { settings["Data:Folder"]!, app.Environment.ContentRootPath }.Select(folder => {
    try { File.WriteAllText(Path.Combine(folder, "written"), "x"); return "writable"; } catch (UnauthorizedAccessException) { return "protected"; }
})));
app.Run();
'@
        # global.json counts for the folder in which dotnet is started.
        Push-Location "$work\source"
        try { dotnet publish MyApp.csproj --configuration Release --output "$work\built" | ForEach-Object { Write-Host $_ } } finally { Pop-Location }
        if ($LASTEXITCODE) { throw 'The application could not be built.' }

        function Get-Page([string]$Url, [switch]$Head) {
            $name = ([uri]$Url).Host
            $options = @('--silent', '--insecure', '--noproxy', '*', '--max-time', '30', '--resolve', "${name}:80:127.0.0.1", '--resolve', "${name}:443:127.0.0.1")
            if ($Head) { $options += '--dump-header', '-', '--output', 'NUL' }
            return (Invoke-Tool "$env:SystemRoot\System32\curl.exe" ($options + $Url)).Output
        }
        $script:thumbprints = @(New-Certificate)
    }

    AfterAll {
        if (Test-Path $appcmd) { foreach ($name in 'my-app', 'my-files') { $null = & $appcmd delete site $name; $null = & $appcmd delete apppool $name } }
        $null = netsh.exe http delete sslcert hostnameport=app.example.com:443
        Unregister-ScheduledTask -TaskName my-app-backup, my-app-logs -Confirm:$false -ErrorAction SilentlyContinue
        # With the path right here: only then does Remove-Item know -DeleteKey.
        foreach ($thumbprint in $thumbprints) { Remove-Trust $thumbprint; Remove-Item "Cert:\LocalMachine\My\$thumbprint" -DeleteKey -ErrorAction SilentlyContinue }
        Remove-Item $app, "$env:ProgramFiles\my-files" -Recurse -Force -ErrorAction SilentlyContinue
        $window.Dispose()
    }

    It 'prepares the server' {
        $null = Invoke-Step '1 Get the toolkit' 2
        $output = Invoke-Step '2 Prepare IIS' 1, 2, 3, 4
        $output | Should -Match 'Valid.*O=Microsoft Corporation'
        $output | Should -Match '(?m)^\s*(0|3010)\s*$'
        (& $appcmd list config /section:system.webServer/globalModules) -join '' | Should -BeLike '*AspNetCoreModuleV2*'
        $output = Invoke-Step '3 Import the certificate'
        $output | Should -Match "Thumbprint\s*: $($thumbprints[0])"
        $output | Should -Match 'HasPrivateKey\s*: True'
        $output | Should -Match 'DnsNameList\s*: \{app\.example\.com\}'
    }

    It 'installs the application' {
        Set-Release 'built' '1.0.0'
        # Every user can create files on a new disk.
        @('S-1-5-11', 'S-1-5-32-545' | ForEach-Object { Get-Rule "$disk\" $_ }) | Should -Not -BeNullOrEmpty
        foreach ($i in 1, 2) { $null = Invoke-Step '4 Copy your application to the server' }
        Assert-Closed "$disk\Apps", $app, "$app\releases", "$app\releases\1.0.0\version.txt", "$app\data", "$app\logs"
        $null = Invoke-Step '5 Create the application pool'
        Wait-Account 'IIS AppPool\my-app'
        $null = Invoke-Step '6 Give it its rights'
        Assert-Closed "$app\releases", "$app\releases\1.0.0\version.txt", "$app\data" (Get-AccountSid 'IIS AppPool\my-app')
        Assert-Closed $app, "$app\logs"
        foreach ($i in 1, 2) { $null = Invoke-Step '7 Settings and passwords' }
        $null = Invoke-Step '8 Create the site' 1
        Wait-Answer { Invoke-Step '8 Create the site' 2 } '*200 OK*version 1.0.0*'
        # With its name, because /config leaves out what is the default.
        $settings = [ordered]@{
            'managedRuntimeVersion' = ''; 'startMode' = 'AlwaysRunning'; 'processModel.idleTimeout' = '00:00:00'; 'processModel.shutdownTimeLimit' = '00:00:30'
            'recycling.periodicRestart.time' = '00:00:00'; 'processModel.loadUserProfile' = 'true'; 'processModel.setProfileEnvironment' = 'true'
        }
        foreach ($name in $settings.Keys) { "$(& $appcmd list apppool my-app "/text:$name")" | Should -Be $settings[$name] -Because $name }
        & $appcmd list app my-app/ /text:preloadEnabled | Should -Be 'true'
    }

    It 'gives it HTTPS, its own account, its password and its rights' {
        # In a new window, the reader has forgotten the thumbprint. The site must not lead to an address that does not answer.
        $variables = $window.Runspace.SessionStateProxy
        $certificate = $variables.GetVariable('certificate')
        $variables.SetVariable('certificate', $null)
        $null = Invoke-Step '9 Switch on HTTPS' 1 -MayFail
        & $appcmd list site my-app /text:bindings | Should -Not -BeLike '*https*'
        & $appcmd list site my-app /text:hsts.enabled | Should -Be 'false'
        $variables.SetVariable('certificate', $certificate)
        $null = Invoke-Step '9 Switch on HTTPS' 1
        Wait-Answer { Invoke-Step '9 Switch on HTTPS' 2 } '*200 *version 1.0.0*https://app.example.com/*'
        $redirect = Get-Page 'http://app.example.com/path?a=b' -Head
        # Microsoft does not document which of these it is.
        $redirect | Should -Match '^HTTP/1.1 30[1278] '
        $redirect | Should -Match 'Location: https://app\.example\.com/path\?a=b'
        Get-Page 'https://app.example.com/health' -Head | Should -Match 'Strict-Transport-Security: max-age=300'
        $binding = (netsh.exe http show sslcert hostnameport=app.example.com:443) -join "`n"
        $binding | Should -Match $thumbprints[0]
        $binding | Should -Match 'Legacy TLS[^\r\n]*: *Set'
        $script:sid = Get-AccountSid 'IIS AppPool\my-app'
        Get-Page 'https://app.example.com/who' | Should -BeExactly "$sid|$secret"
        Get-Page 'https://app.example.com/write' | Should -Be 'writable|protected'
        # IIS starts it again with another value.
        & "$toolkit\by-hand\windows\set-pool-variable.ps1" my-app ConnectionStrings__Default other
        Wait-Answer { Get-Page 'https://app.example.com/who' } '*|other'
        $null = Invoke-Step '7 Settings and passwords' 2
        Wait-Answer { (Get-Page 'https://app.example.com/who') -ceq "$sid|$secret" } 'True'
        # No other user can read the data, nor the passwords.
        foreach ($path in "$app\data", "$env:SystemRoot\System32\inetsrv\config\applicationHost.config", 'C:\inetpub\history') {
            foreach ($group in 'S-1-5-32-545', 'S-1-5-11', 'S-1-1-0') { Get-Rule $path $group | Should -BeNullOrEmpty -Because $path }
        }
    }

    It 'goes back from a broken version by itself, and updates to one that works' {
        Set-Release 'built' 'broken'
        $null = Invoke-Step '10 Update, and go back' 1
        Invoke-Step '10 Update, and go back' 2 -MayFail | Should -BeLike '*my-app: from 1.0.0 to 1.1.0*answers with the error 500*this version is broken*Putting 1.0.0 back*1.0.0 runs again*'
        Get-ExitCode | Should -Be 1
        Get-Page 'https://app.example.com/health' | Should -Be 'version 1.0.0'
        Invoke-Step '11 Logs' 1 -MayFail | Should -BeLike '*this version is broken*'
        Set-Content "$app\releases\1.1.0\version.txt" '1.1.0'
        Invoke-Step '10 Update, and go back' 2 | Should -BeLike '*my-app 1.1.0 runs*'
        Get-ExitCode | Should -Be 0
        Get-Page 'https://app.example.com/health' | Should -Be 'version 1.1.0'
        # The way back is the same command, and a wrong address changes nothing.
        & "$toolkit\by-hand\windows\update-site.ps1" my-app 1.0.0 https://other.example.com/health
        $LASTEXITCODE | Should -Be 2
        & "$toolkit\by-hand\windows\update-site.ps1" my-app 1.0.0 https://app.example.com/health
        $LASTEXITCODE | Should -Be 0
        Get-Page 'https://app.example.com/health' | Should -Be 'version 1.0.0'
    }

    It 'deletes old logs at night, and only those of this site' {
        $logs = "$app\logs\W3SVC$(& $appcmd list site my-app /text:id)"
        # What IIS itself has written, with the requests of the steps above
        $null = Get-Page 'https://app.example.com/health'
        $null = netsh.exe http flush logbuffer
        Wait-Answer { Get-ChildItem "$logs\u_ex*.log" -ErrorAction SilentlyContinue | Get-Content | Where-Object { $_ -like '* /health *' } | Select-Object -First 1 } '* GET /health *'
        Assert-Closed (Get-ChildItem "$logs\u_ex*.log").FullName
        foreach ($folder in $logs, "$app\logs\W3SVC99999") {
            $null = New-Item -ItemType Directory $folder -Force
            foreach ($name in 'old', 'new') { Set-Content "$folder\$name.log" '' }
            (Get-Item "$folder\old.log").LastWriteTime = (Get-Date).AddDays(-31)
        }
        foreach ($i in 1, 2) { $null = Invoke-Step '11 Logs' 2 }
        Start-ScheduledTask -TaskName my-app-logs
        Wait-Answer { Test-Path "$logs\old.log" } 'False'
        Test-Path "$logs\new.log" | Should -BeTrue
        Test-Path "$app\logs\W3SVC99999\old.log" | Should -BeTrue
        Remove-Item "$app\logs\W3SVC99999", "$logs\new.log" -Recurse
    }

    It 'backs up the data, and brings it back' { Assert-Backup }

    It 'passes the check for production, once its certificate is trusted' {
        Invoke-Check 'my-app', 'https://app.example.com/health' | Should -BeLike '*FIX   https://app.example.com/health does not work*'
        Add-Trust $thumbprints[0]
        $output = Invoke-Check 'my-app', 'https://app.example.com/health'
        ($output -csplit 'This server')[0] | Should -Not -Match '(?m)^  FIX '
        $output | Should -BeLike ('my-app, a site in IIS*ok    It runs*ok    It starts with the server*ok    It runs as IIS AppPool\my-app, an account*It runs 1.0.0*ok    Only administrators can change its files*ok    Ordinary users of this server cannot read the program*' +
            'ok    https://app.example.com/health answers on this server*LOOK  https://app.example.com/health does not work from here: curl: *ok    The certificate is good until*ok    http://app.example.com leads to HTTPS*ok    The backup ran without an error*LOOK  Nobody gets a message*')
    }

    It 'gets a command that closes its folder, and works afterwards' {
        Assert-ClosedByCheck 'my-app', 'https://app.example.com/health'
        $null = & $appcmd stop apppool my-app
        Wait-Answer { & $appcmd list apppool my-app /text:state } 'Stopped'
        $null = & $appcmd start apppool my-app
        Wait-Answer { Get-Page 'https://app.example.com/health' } 'version 1.0.0'
    }

    It 'takes a new certificate' {
        $script:thumbprints += New-Certificate
        $null = Invoke-Step '3 Import the certificate'
        $null = Invoke-Step '13 A new certificate'
        (netsh.exe http show sslcert hostnameport=app.example.com:443) -join "`n" | Should -Match $thumbprints[1]
        Get-Page 'https://app.example.com/health' | Should -Be 'version 1.0.0'
    }

    It 'leaves its files when it is removed, and then nothing' {
        $null = Invoke-Step 'Remove it' 1
        Test-Path "$app\data\written" | Should -BeTrue
        foreach ($path in "$app\data", "$app\releases") { Get-Rule $path $sid | Should -BeNullOrEmpty }
        & $appcmd list site my-app | Should -BeNullOrEmpty
        & $appcmd list apppool my-app | Should -BeNullOrEmpty
        $null = netsh.exe http show sslcert hostnameport=app.example.com:443
        $LASTEXITCODE | Should -Not -Be 0
        Get-ScheduledTask -TaskName 'my-app*' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        [System.IO.File]::ReadAllText("$env:SystemRoot\System32\inetsrv\config\applicationHost.config") | Should -Not -Match 'apppool.{0,3}my-app|name="my-app"'
        Wait-Answer { $null = Invoke-Step 'Remove it' 2 -MayFail; Test-Path $app } 'False'
    }

    It 'has run every command' {
        Assert-Complete @{
            '1 Get the toolkit, block 1' = $clone
            '2 Prepare IIS, block 5' = 'This is the command for Windows 10 and 11, and the build machine is a server.'
        }
    }

    It 'installs a site made of files, whose addresses are no files, on the disk of Windows' {
        $values['D:\Apps'] = $env:ProgramFiles
        $values['my-app'] = 'my-files'
        $values['app.example.com'] = 'files.example.com'
        $values['/health'] = '/'
        Set-Content "$work\files\index.html" 'the page'
        Set-Content "$work\files\web.config" (Get-GuideBlock (Join-Path $repo 'docs\by-hand\iis.md') 'xml').Text
        Set-Release 'files' '1.0.0'
        $null = Invoke-Step '1 Get the toolkit' 2
        # Without the block for a second disk
        $null = Invoke-Step '4 Copy your application to the server' 2, 3
        Assert-Closed "$env:ProgramFiles\my-files", "$env:ProgramFiles\my-files\releases\1.0.0\index.html"
        $null = Invoke-Step '5 Create the application pool'
        Wait-Account 'IIS AppPool\my-files'
        $null = Invoke-Step '6 Give it its rights'
        $null = Invoke-Step '8 Create the site' 1
        Wait-Answer { Invoke-Step '8 Create the site' 2 } '*200 OK*the page*'
        Get-Page 'http://files.example.com/orders/17?x=1' -Head | Should -Match '^HTTP/1.1 200 '
        Get-Page 'http://files.example.com/orders/17?x=1' | Should -Be 'the page'
        Get-Page 'http://files.example.com/version.txt' | Should -Be '1.0.0'
        & $appcmd list site my-files /text:logFile.directory | Should -Be "$env:ProgramFiles\my-files\logs"
    }
}

Describe 'Windows service by hand' {
    BeforeAll {
        if (-not (Test-Path "$env:ProgramFiles\nodejs\node.exe")) { throw "These tests need Node.js in $env:ProgramFiles\nodejs. Install it with: winget install OpenJS.NodeJS.LTS" }
        $script:backup = 'A job at night'
        $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $script:port = $listener.LocalEndpoint.Port
        $listener.Stop()
        Open-Window 'windows-service.md' ([ordered]@{
                # There is no second server. The task writes into a folder.
                '\\backup.example.com\my-app' = $share
                '8080' = "$port"
            })
        $null = New-Item -ItemType Directory "$work\service", "$work\node" -Force
        # A real service, compiled with what every Windows brings along. It answers with its version, its account, the file with its
        # secrets, and where it can write.
        Set-Content "$work\service.cs" @'
using System; using System.IO; using System.Net; using System.Net.Sockets; using System.ServiceProcess; using System.Text; using System.Threading;
class App : ServiceBase {
    static void Main() { Run(new App()); }
    static string Write(string folder) {
        try { File.WriteAllText(Path.Combine(folder, "written"), "x"); return "writable"; } catch (UnauthorizedAccessException) { return "protected"; }
    }
    protected override void OnStart(string[] args) {
        string home = AppDomain.CurrentDomain.BaseDirectory;
        string version = File.ReadAllText(Path.Combine(home, "version.txt")).Trim();
        if (version == "broken") throw new Exception("broken");
        string answer = "version " + version + "|" + System.Security.Principal.WindowsIdentity.GetCurrent().Name + "|"
            + File.ReadAllText(Environment.GetEnvironmentVariable("SECRETS_FILE")).Trim() + "|" + Write(Environment.GetEnvironmentVariable("DATA_FOLDER")) + "|" + Write(home);
        var url = new Uri(Environment.GetEnvironmentVariable("ASPNETCORE_URLS"));
        var listener = new TcpListener(IPAddress.Parse(url.Host), url.Port);
        listener.Start();
        var thread = new Thread(() => {
            while (true) {
                using (var client = listener.AcceptTcpClient()) {
                    try {
                        var stream = client.GetStream();
                        stream.Read(new byte[4096], 0, 4096);
                        var bytes = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: " + answer.Length + "\r\n\r\n" + answer);
                        stream.Write(bytes, 0, bytes.Length);
                    } catch (IOException) { }
                }
            }
        });
        thread.IsBackground = true;
        thread.Start();
    }
}
'@
        $null = & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$work\service\MyApp.exe" /r:System.ServiceProcess.dll "$work\service.cs"
        Set-Content "$work\node\server.js" @'
const fs = require('fs'), path = require('path');
const version = fs.readFileSync('version.txt', 'utf8').trim();
if (version === 'broken') { console.error('this version is broken'); process.exit(3); }
const write = (folder) => { try { fs.writeFileSync(path.join(folder, 'written'), 'x'); return 'writable'; } catch { return 'protected'; } };
const answer = ['version ' + version, require('os').userInfo().username, process.env.SECRET, write(process.env.DATA_FOLDER), write('.')].join('|');
require('http').createServer((request, response) => response.end(answer)).listen(process.env.PORT, process.env.HOST, () => console.log('started ' + version));
'@
        function Get-Page { return (Invoke-Tool "$env:SystemRoot\System32\curl.exe" @('--silent', '--noproxy', '*', '--max-time', '5', "http://127.0.0.1:$port/health")).Output }
    }

    AfterAll {
        Unregister-ScheduledTask -TaskName my-app, my-app-backup -Confirm:$false -ErrorAction SilentlyContinue
        Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
        $null = sc.exe delete my-app
        Remove-LocalUser my-app -ErrorAction SilentlyContinue
        Remove-Item $app -Recurse -Force -ErrorAction SilentlyContinue
        $window.Dispose()
    }

    It 'installs a service with an account of its own' {
        $null = Invoke-Step 'Get the toolkit' 2
        Set-Release 'service' '1.0.0'
        $null = Invoke-Step 'Copy your program to the server'
        Assert-Closed "$disk\Apps", $app, "$app\releases", "$app\releases\1.0.0\version.txt", "$app\data"
        Invoke-Step '1 Create the service' | Should -Match '(?m)^\s*0\s*$'
        $null = Invoke-Step '2 Give it its rights'
        $null = Invoke-Step '3 Settings and passwords' 1, 2
        # What the reader writes in Notepad. The same step again leaves it alone.
        Set-Content "$app\secrets.json" $secret
        $null = Invoke-Step '3 Settings and passwords' 1, 2
        $null = Invoke-Step '4 Start it, also after a crash' 1
        Wait-Answer { Invoke-Step '4 Start it, also after a crash' 2 } "*200 OK*version 1.0.0|NT SERVICE\my-app|$secret|writable|protected*NT SERVICE\my-app*"
        (Invoke-Tool "$env:SystemRoot\System32\sc.exe" @('qfailureflag', 'my-app')).Output | Should -Match ':\s*(TRUE|1)'
        (Get-CimInstance Win32_Service -Filter "Name='my-app'").PathName | Should -Be "`"$app\releases\1.0.0\MyApp.exe`""
        foreach ($path in "$app\data", "$app\secrets.json") { Get-Rule $path 'S-1-5-32-545' | Should -BeNullOrEmpty }
        Assert-Closed "$app\releases\1.0.0\version.txt", "$app\data", "$app\secrets.json" (Get-AccountSid 'NT SERVICE\my-app')
        (Get-Rule "$app\secrets.json" (Get-AccountSid 'NT SERVICE\my-app')).FileSystemRights | Should -Be 'Read, Synchronize'
        Get-NetTCPConnection -LocalPort $port -State Listen | Select-Object -ExpandProperty LocalAddress | Should -Be '127.0.0.1'
    }

    It 'starts the service again after a crash' {
        Invoke-Step '4 Start it, also after a crash' 3 | Should -BeLike '*200 OK*version 1.0.0*'
    }

    It 'passes the check for production as a service, apart from HTTPS' {
        $address = 'https://app.example.com/health'
        $output = Invoke-Check 'my-app', $address
        @($output -split '\r?\n' | Where-Object { $_ -like '  FIX *' })[0] | Should -BeLike "*$address does not work"
        $output | Should -BeLike ('my-app, a Windows service*ok    It runs*ok    It starts with the server*ok    Windows starts it again after a crash*ok    It runs as NT SERVICE\my-app*It runs 1.0.0*' +
            '*ok    Only administrators can change its files*ok    No secret in its environment variables*ok    Only administrators and the application can read *secrets.json*ok    It listens only on this server*LOOK  There is no task named my-app-backup*')
        $output.Contains($secret) | Should -BeFalse
        # What it says about a gap closes the gap.
        Remove-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\my-app -Name FailureActions, FailureActionsOnNonCrashFailures
        $output = Invoke-Check 'my-app', $address
        $output | Should -BeLike '*FIX   Windows does not start it again after every crash*'
        foreach ($command in [regex]::Matches($output, '(?m)^ +(?:Run|Then): (sc\.exe [^\r\n]+)')) { $null = & ([scriptblock]::Create($command.Groups[1].Value)) }
        Invoke-Check 'my-app', $address | Should -BeLike '*ok    Windows starts it again after a crash*'
    }

    It 'gets a command that closes the folder of the service, which works afterwards' {
        Assert-ClosedByCheck 'my-app', 'https://app.example.com/health'
        Restart-Service my-app
        Wait-Answer { Get-Page } "version 1.0.0|NT SERVICE\my-app|$secret|writable|protected"
    }

    It 'takes the service back from a broken version by itself, and updates to one that works' {
        Set-Release 'service' 'broken'
        $null = Invoke-Step '5 Update, and go back' 1
        Invoke-Step '5 Update, and go back' 2 -MayFail | Should -BeLike '*my-app: from 1.0.0 to 1.1.0*Putting 1.0.0 back*1.0.0 runs again*'
        Get-ExitCode | Should -Be 1
        Get-Page | Should -BeLike 'version 1.0.0|NT SERVICE\my-app|*'
        Invoke-Step '6 Logs' -MayFail | Should -BeLike '*my-app*'
        Set-Content "$app\releases\1.1.0\version.txt" '1.1.0'
        Invoke-Step '5 Update, and go back' 2 | Should -BeLike '*my-app 1.1.0 runs*'
        Get-ExitCode | Should -Be 0
        Get-Page | Should -BeLike 'version 1.1.0|NT SERVICE\my-app|*'
        (Get-CimInstance Win32_Service -Filter "Name='my-app'").PathName | Should -Be "`"$app\releases\1.1.0\MyApp.exe`""
        & "$toolkit\by-hand\windows\update-service.ps1" my-app 1.0.0 "http://127.0.0.1:$port/health"
        $LASTEXITCODE | Should -Be 0
        Get-Page | Should -BeLike 'version 1.0.0|*'
    }

    It 'leaves the files of the service when it is removed, and then nothing' {
        $sid = Get-AccountSid 'NT SERVICE\my-app'
        $null = Invoke-Step 'Remove the service' 1
        Get-Service my-app -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        foreach ($path in "$app\data", "$app\releases", "$app\secrets.json") { Get-Rule $path $sid | Should -BeNullOrEmpty }
        Test-Path "$app\data\written" | Should -BeTrue
        Wait-Answer { $null = Invoke-Step 'Remove the service' 2 -MayFail; Test-Path $app } 'False'
    }

    It 'installs any other program as a task' {
        Set-Release 'node' '1.0.0'
        $null = Invoke-Step 'Copy your program to the server'
        # A second time changes nothing.
        foreach ($i in 1, 2) { $null = Invoke-Step '1 Its account, folders and rights' }
        $user = Get-LocalUser my-app
        $user.PasswordExpires | Should -BeNullOrEmpty
        $user.UserMayChangePassword | Should -BeFalse
        # In no group. net.exe also works when a group has an account that is deleted.
        (net.exe localgroup Administrators) + (net.exe localgroup Users) | Should -Not -Contain 'my-app'
        $null = Invoke-Step '2 Settings and passwords' 1
        # What the reader writes in Notepad
        Add-Content "$app\settings.env" '# a comment', "SECRET=$secret"
        $null = Invoke-Step '3 The file that starts it' 1
        Add-Content "$app\start.cmd" 'rem changed'
        # The same steps again leave these files alone.
        $null = Invoke-Step '2 Settings and passwords' 1
        $null = Invoke-Step '3 The file that starts it' 1
        Get-Content "$app\settings.env" -Tail 1 | Should -BeExactly "SECRET=$secret"
        Get-Content "$app\start.cmd" -Tail 1 | Should -Be 'rem changed'
        # A second time creates the task anew.
        foreach ($i in 1, 2) { $null = Invoke-Step '4 The task' 1 }
        Wait-Answer { Get-Page } "version 1.0.0|my-app|$secret|writable|protected"
        Assert-Closed $app, "$app\releases\1.0.0\version.txt", "$app\data", "$app\logs", "$app\settings.env" $user.SID.Value
        Invoke-Step '4 The task' 2 | Should -BeLike '*200 OK*version 1.0.0*started 1.0.0*'
        foreach ($path in "$app\data", "$app\logs", "$app\settings.env") { Get-Rule $path 'S-1-5-32-545' | Should -BeNullOrEmpty }
        $settings = (Get-ScheduledTask -TaskName my-app).Settings
        $settings.ExecutionTimeLimit | Should -Be 'PT0S'
        $settings.DisallowStartIfOnBatteries | Should -BeFalse
        Get-NetTCPConnection -LocalPort $port -State Listen | Select-Object -ExpandProperty LocalAddress | Should -Be '127.0.0.1'
    }

    It 'starts the program again after a crash' {
        Invoke-Step '4 The task' 3 | Should -BeLike '*200 OK*version 1.0.0*'
    }

    It 'passes the check for production as a task, apart from HTTPS' {
        $output = Invoke-Check 'my-app', 'https://app.example.com/health', '-Port', "$port"
        @($output -split '\r?\n' | Where-Object { $_ -like '  FIX *' })[0] | Should -BeLike '*https://app.example.com/health does not work'
        $output | Should -BeLike ('my-app, a scheduled task*ok    It runs*ok    It starts with the server*ok    Windows starts it again after a crash*ok    It runs as *my-app*It runs 1.0.0*' +
            '*ok    Only administrators can change its files*ok    Ordinary users of this server cannot read the program*ok    Only administrators and the application can read *settings.env*ok    It listens only on this server*')
        $output | Should -Not -BeLike '*Other programs can run as LOCAL SERVICE*'
        $output.Contains($secret) | Should -BeFalse
    }

    It 'gets a command that closes the folder of the task, also when its account had its right only as one of all users' {
        $null = icacls.exe $app /remove:g "$env:COMPUTERNAME\my-app"
        Assert-ClosedByCheck 'my-app', 'https://app.example.com/health', '-Port', "$port"
        (Get-Rule $app (Get-LocalUser my-app).SID.Value).FileSystemRights | Should -Be 'ReadAndExecute, Synchronize'
        $null = Invoke-Step '5 Stop and start' 1
        $null = Invoke-Step '5 Stop and start' 2
        Wait-Answer { Get-Page } "version 1.0.0|my-app|$secret|writable|protected"
    }

    It 'moves a task from LOCAL SERVICE to an account of its own' {
        # What the page did before there were accounts for one program
        $null = icacls.exe $app /grant '*S-1-5-19:(OI)(CI)RX'
        foreach ($path in "$app\data", "$app\logs") { $null = icacls.exe $path /grant '*S-1-5-19:(OI)(CI)M' }
        $null = icacls.exe "$app\settings.env" /grant '*S-1-5-19:R'
        & "$toolkit\by-hand\windows\register-task.ps1" my-app "$app\start.cmd" 'LOCAL SERVICE'
        $LASTEXITCODE | Should -Be 0
        Wait-Answer { Get-Page } "version 1.0.0|LOCAL SERVICE|$secret|writable|protected"
        $output = Invoke-Check 'my-app', 'https://app.example.com/health', '-Port', "$port"
        $output | Should -BeLike '*LOOK  Other programs can run as LOCAL SERVICE too*'
        @($output -split '\r?\n' | Where-Object { $_ -like '  FIX *' })[0] | Should -BeLike '*https://app.example.com/health does not work'

        $null = Invoke-Step '1 Its account, folders and rights'
        $null = Invoke-Step '2 Settings and passwords' 1
        $null = Invoke-Step '4 The task' 1
        $null = icacls.exe $app /remove:g '*S-1-5-19' /T /Q
        Wait-Answer { Get-Page } "version 1.0.0|my-app|$secret|writable|protected"
        Assert-Closed $app, "$app\data", "$app\logs", "$app\settings.env" (Get-LocalUser my-app).SID.Value
    }

    It 'stops the program until somebody starts it' {
        $null = Invoke-Step '5 Stop and start' 1
        Start-Sleep -Seconds 75
        Get-Page | Should -BeNullOrEmpty
        Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object CommandLine -like '*\my-app\start.cmd*' | Should -BeNullOrEmpty
        $null = Invoke-Step '5 Stop and start' 2
        Wait-Answer { Get-Page } 'version 1.0.0|*'
    }

    It 'takes the program back from a broken version by itself, and updates to one that works' {
        Set-Release 'node' 'broken'
        $null = Invoke-Step '6 Update, and go back' 1
        Invoke-Step '6 Update, and go back' 2 -MayFail | Should -BeLike '*my-app: from 1.0.0 to 1.1.0*this version is broken*Putting 1.0.0 back*1.0.0 runs again*'
        Get-ExitCode | Should -Be 1
        Get-Page | Should -BeLike 'version 1.0.0|my-app|*'
        Set-Content "$app\releases\1.1.0\version.txt" '1.1.0'
        Invoke-Step '6 Update, and go back' 2 | Should -BeLike '*my-app 1.1.0 runs*'
        Get-ExitCode | Should -Be 0
        Get-Page | Should -BeLike 'version 1.1.0|my-app|*'
        # It stays up when the task starts again after a minute.
        Start-Sleep -Seconds 75
        Get-Page | Should -BeLike 'version 1.1.0|*'
        & "$toolkit\by-hand\windows\update-task.ps1" my-app 1.0.0 "http://127.0.0.1:$port/health"
        $LASTEXITCODE | Should -Be 0
        Get-Page | Should -BeLike 'version 1.0.0|*'
    }

    It 'runs a job at night, and brings the data back' {
        Assert-Backup
        $null = Invoke-Step $backup 5
    }

    It 'leaves the files of the program when the task is removed, and then nothing' {
        $sid = (Get-LocalUser my-app).SID.Value
        $null = Invoke-Step 'Remove the task' 1
        Get-LocalUser my-app -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        foreach ($path in $app, "$app\data", "$app\logs", "$app\settings.env") { Get-Rule $path $sid | Should -BeNullOrEmpty }
        Get-ScheduledTask -TaskName 'my-app*' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Page | Should -BeNullOrEmpty
        Test-Path "$app\data\written" | Should -BeTrue
        Wait-Answer { $null = Invoke-Step 'Remove the task' 2 -MayFail; Test-Path $app } 'False'
    }
}

Describe 'HTTPS in front of a program by hand' {
    BeforeAll {
        $openssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $openssl) { throw 'These tests need openssl.exe, which comes with Git for Windows.' }
        $script:python = (Get-Command python.exe).Source
        $script:site = 'C:\inetpub\proxy-app.example.com'
        if (Test-Path $site) { throw "$site exists already. These tests would delete it." }
        # Nobody trusts the certificate of this test.
        Open-Window 'windows-service.md' ([ordered]@{ '--resolve' = '--insecure --resolve' })
        # The same kind of certificate as in Iis.Tests.ps1, because Python has to accept it.
        function New-Certificate {
            [System.IO.File]::WriteAllText("$work\openssl.cnf", "[req]`ndistinguished_name=n`nx509_extensions=e`nprompt=no`n[n]`nCN=app.example.com`n[e]`nsubjectAltName=DNS:app.example.com`nbasicConstraints=critical,CA:TRUE`nsubjectKeyIdentifier=hash`n")
            cmd.exe /c "`"$openssl`" req -x509 -newkey rsa:2048 -nodes -days 2 -config `"$work\openssl.cnf`" -keyout `"$work\key.pem`" -out `"$work\cert.pem`" 2>nul"
            $env:PTK_SECRET = $secret
            & $openssl pkcs12 -export -inkey "$work\key.pem" -in "$work\cert.pem" -out "$work\app.pfx" -passout env:PTK_SECRET
            $env:PTK_SECRET = $null
            return (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 "$work\cert.pem").Thumbprint
        }
        $script:thumbprints = @(New-Certificate)
        # The program of the reader. It answers with what it has received.
        $env:BIND = '127.0.0.1'
        $script:program = Start-Process $python "`"$repo\tests\reverse-proxy\backend.py`"" -PassThru -WindowStyle Hidden
        $env:BIND = $null
        function Get-Binding { return (Invoke-Tool "$env:SystemRoot\System32\netsh.exe" @('http', 'show', 'sslcert', 'hostnameport=app.example.com:443')) }
        function Assert-Proxy {
            # Its own address and not 127.0.0.1, so that the address of the client is known
            $address = & $python -c 'import socket; print(socket.gethostbyname(socket.gethostname()))'
            $output = & $python "$repo\tests\reverse-proxy\check.py" $address app.example.com "$work\cert.pem"
            $code = $LASTEXITCODE
            $output | ForEach-Object { Write-Host "  $_" }
            $code | Should -Be 0 -Because ($output -join "`n")
        }
    }

    AfterAll {
        Stop-Process -Id $program.Id -Force -ErrorAction SilentlyContinue
        if (Test-Path $appcmd) { $null = & $appcmd delete site proxy-app.example.com; $null = & $appcmd delete apppool proxy-app.example.com }
        $null = netsh.exe http delete sslcert hostnameport=app.example.com:443
        # With the path right here: only then does Remove-Item know -DeleteKey.
        foreach ($thumbprint in $thumbprints) { Remove-Item "Cert:\LocalMachine\My\$thumbprint" -DeleteKey -ErrorAction SilentlyContinue }
        Unregister-ScheduledTask -TaskName my-app-logs -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item $site, $app -Recurse -Force -ErrorAction SilentlyContinue
        $window.Dispose()
    }

    It 'installs the modules of Microsoft' {
        $null = Invoke-Step 'Get the toolkit' 2
        $output = Invoke-Step '1 Install IIS and two modules' 1
        # PowerShell prints this as a table or as a list.
        [regex]::Matches($output, '\bValid\b').Count | Should -Be 2
        [regex]::Matches($output, '\bO=Microsoft Corporation\b').Count | Should -Be 2
        Invoke-Step '1 Install IIS and two modules' 2 | Should -Match '(?m)^\s*(0|3010)\s*$'
        $modules = (& "$env:SystemRoot\System32\inetsrv\appcmd.exe" list config /section:system.webServer/globalModules) -join ''
        foreach ($module in 'RewriteModule', 'ApplicationRequestRouting', 'WebSocketModule') { $modules | Should -BeLike "*`"$module`"*" }
        Invoke-Step '2 Import the certificate' | Should -Match "Thumbprint\s*: $($thumbprints[0])"
    }

    It 'passes the same checks as nginx and Apache, also after a second run' {
        foreach ($i in 1, 2) { $null = Invoke-Step '3 Create the site' }
        (Get-Binding).Output | Should -Match 'Legacy TLS[^\r\n]*: *Set'
        Wait-Answer { Invoke-Step '4 Look at it' 1 } '* 200 *301 *Location: https://app.example.com/health*127.0.0.1*'
        $output = Invoke-Step '4 Look at it' 1
        $output | Should -Not -Match '6\.6\.6\.6|0\.0\.0\.0|Strict-Transport-Security|X-Powered-By|Microsoft-IIS'
        Assert-Proxy
    }

    It 'writes the log of the requests next to the program, and deletes old ones' {
        foreach ($i in 1, 2) { $null = Invoke-Step 'The log of the requests' }
        $logs = "$app\iis-logs\W3SVC$(& $appcmd list site proxy-app.example.com /text:id)"
        # Another run of setup.ps1 leaves it there.
        $null = Invoke-Step '3 Create the site'
        Wait-Answer { Invoke-Step '4 Look at it' 1 } '* 200 *'
        $null = netsh.exe http flush logbuffer
        Wait-Answer { Get-ChildItem "$logs\u_ex*.log" -ErrorAction SilentlyContinue | Get-Content | Where-Object { $_ -like '* /health *' } | Select-Object -First 1 } '* /health *'
        Set-Content "$logs\old.log" ''
        (Get-Item "$logs\old.log").LastWriteTime = (Get-Date).AddDays(-31)
        Start-ScheduledTask -TaskName my-app-logs
        Wait-Answer { Test-Path "$logs\old.log" } 'False'
    }

    It 'can tell browsers to use only HTTPS' {
        $null = Invoke-Step '5 Later: only HTTPS'
        Wait-Answer { Invoke-Step '4 Look at it' 1 } '* 200 *Strict-Transport-Security: max-age=31536000*'
        Assert-Proxy
    }

    It 'takes a new certificate' {
        $script:thumbprints += New-Certificate
        $null = Invoke-Step '2 Import the certificate'
        $null = Invoke-Step '5 Later: only HTTPS'
        (Get-Binding).Output | Should -Match $thumbprints[1]
        # It trusts only the new one.
        Assert-Proxy
    }

    It 'leaves only what other sites can need' {
        $null = Invoke-Step 'Remove the site'
        & $appcmd list site proxy-app.example.com | Should -BeNullOrEmpty
        & $appcmd list apppool proxy-app.example.com | Should -BeNullOrEmpty
        (Get-Binding).Code | Should -Not -Be 0
        Test-Path $site | Should -BeFalse
        Get-ScheduledTask -TaskName 'my-app*' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'has run every command of the page, with those above' {
        $reason = 'It opens a window. The test writes into the file itself.'
        Assert-Complete @{
            'Get the toolkit, block 1' = $clone
            '3 Settings and passwords, block 3' = $reason
            '2 Settings and passwords, block 2' = $reason
            '3 The file that starts it, block 2' = $reason
            '4 Look at it, block 2' = 'It is for another computer, and there is none. The test looks at the address where the program listens.'
        }
    }
}

Describe 'Go live on Windows' {
    BeforeAll {
        # What the reader has from the other page: a site made of files, with HTTPS. This server has no second disk.
        $script:app = Join-Path $env:ProgramFiles 'my-app'
        Open-Window 'iis.md' ([ordered]@{ 'D:\Apps' = $env:ProgramFiles })
        $null = Invoke-Step '1 Get the toolkit' 2
        if (-not (Test-Path $appcmd)) { $null = Invoke-Step '2 Prepare IIS' 1 }
        $script:thumbprints = @(New-Certificate)
        $null = New-Item -ItemType Directory "$work\live" -Force
        Set-Content "$work\live\index.html" 'the page'
        Set-Release 'live' '1.0.0'
        $null = Invoke-Step '3 Import the certificate'
        $null = Invoke-Step '4 Copy your application to the server' 2, 3
        $null = Invoke-Step '5 Create the application pool'
        Wait-Account 'IIS AppPool\my-app'
        $null = Invoke-Step '6 Give it its rights'
        $null = Invoke-Step '8 Create the site' 1
        $null = Invoke-Step '9 Switch on HTTPS' 1
        Set-Content "$app\data\file.txt" 'the data'
        $window.Dispose()

        # The monitoring. It writes down who calls.
        $free = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
        $free.Start()
        $script:monitoring = "http://127.0.0.1:$($free.LocalEndpoint.Port)/"
        $free.Stop()
        $script:listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add($monitoring)
        $listener.Start()
        $script:calls = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        $null = [powershell]::Create().AddScript({
                param($Listener, $Calls)
                while ($Listener.IsListening) {
                    $context = $Listener.GetContext()
                    $null = $Calls.Add($context.Request.RawUrl)
                    $context.Response.Close()
                }
            }).AddArgument($listener).AddArgument($calls).BeginInvoke()

        $script:profiles = @(Get-NetFirewallProfile | Select-Object Name, Enabled, DefaultInboundAction)
        Open-Window 'go-live-windows.md' ([ordered]@{
                # There is no second server. The task writes into a folder.
                '\\backup.example.com\my-app' = $share
                'https://monitoring.example.com/' = $monitoring
                'D:\Apps' = $env:ProgramFiles
                '--resolve' = '--insecure --resolve'
                '/health' = '/'
            })
        Remove-Item "$share\*"
    }

    AfterAll {
        foreach ($entry in $profiles) { Set-NetFirewallProfile -Name $entry.Name -Enabled $entry.Enabled -DefaultInboundAction $entry.DefaultInboundAction }
        Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Set-NetFirewallRule -RemoteAddress Any
        $listener.Close()
        Unregister-ScheduledTask -TaskName my-app-backup -Confirm:$false -ErrorAction SilentlyContinue
        if (Test-Path $appcmd) { $null = & $appcmd delete site my-app; $null = & $appcmd delete apppool my-app }
        $null = netsh.exe http delete sslcert hostnameport=app.example.com:443
        foreach ($thumbprint in $thumbprints) {
            Remove-Trust $thumbprint
            # With the path right here: only then does Remove-Item know -DeleteKey.
            Remove-Item "Cert:\LocalMachine\My\$thumbprint" -DeleteKey -ErrorAction SilentlyContinue
        }
        Remove-Item $app -Recurse -Force -ErrorAction SilentlyContinue
        $window.Dispose()
    }

    It 'makes the server safe' {
        $null = Invoke-Step 'Go live on Windows'
        Invoke-Step '1 Make the server safe' 2 | Should -Not -BeNullOrEmpty
        # Nobody uses Remote Desktop here, so this prints nothing, and no error either.
        $null = Invoke-Step '1 Make the server safe' 3, 4, 5
        $output = Invoke-Step '1 Make the server safe' 6
        foreach ($name in 'Domain', 'Private', 'Public') { $output | Should -Match "(?m)^$name\s+True\s+Block" }
        $output | Should -Match '10\.0\.0\.0/'
        # The virus scanner can be off on a build machine.
        $null = Invoke-Step '1 Make the server safe' 7 -MayFail
        foreach ($entry in Get-NetFirewallProfile) { "$($entry.Enabled) $($entry.DefaultInboundAction)" | Should -Be 'True Block' -Because $entry.Name }
        (Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Get-NetFirewallAddressFilter).RemoteAddress | Should -Not -Contain 'Any'
        (Get-Service W32Time).Status | Should -Be 'Running'
    }

    It 'tells the monitoring about a backup' {
        $null = Invoke-Step '2 Get a message when something is down' 1
        Wait-Answer { $calls -join ' ' } '/ping/my-app'
        Wait-Answer { Invoke-Step '2 Get a message when something is down' 2 } '*LastTaskResult*: 0*'
        @(Get-ChildItem $share).Count | Should -Be 1
        # By hand, it says what happened.
        Invoke-Step '2 Get a message when something is down' 3 | Should -BeLike '*.zip, * KB*Reported to 127.0.0.1*'
        $calls.Count | Should -Be 2
        @(Get-ChildItem $share).Count | Should -Be 2
    }

    It 'brings the data back' {
        Remove-Item "$app\data\file.txt"
        Invoke-Step '3 Bring the backup back on another computer' 1 | Should -BeLike '*file.txt*'
        Get-Content "$app\data\file.txt" | Should -Be 'the data'
        # The folder has kept its rights.
        Get-Rule "$app\data" 'S-1-5-32-545' | Should -BeNullOrEmpty
        Get-Rule "$app\data\file.txt" (Get-AccountSid 'IIS AppPool\my-app') | Should -Not -BeNullOrEmpty
        Wait-Answer { Invoke-Step '3 Bring the backup back on another computer' 2 } '*200 *the page*'
    }

    It 'passes the check, until the site is stopped' {
        Add-Trust $thumbprints[0]
        $output = Invoke-Step '4 Run the check'
        Get-ExitCode | Should -BeIn 0, 1
        ($output -csplit 'This server')[0] | Should -Not -Match '(?m)^  FIX '
        $output | Should -BeLike '*ok    The backup ran without an error the last time*ok    The backup reports to your monitoring*ok    The firewall is on*ok    The time service runs*'
        $output | Should -Not -BeLike '*/ping*'
        $null = & $appcmd stop site my-app
        Invoke-Check 'my-app', 'https://app.example.com/' | Should -BeLike '*FIX   The site is stopped*FIX   https://app.example.com/ does not work*'
        $null = & $appcmd start site my-app
    }

    It 'deletes an old version' {
        $null = New-Item "$app\releases\0.9.0\old.txt" -Force
        Invoke-Step '6 Every month' 2 | Should -BeLike '*0.9.0*'
        Get-ChildItem "$app\releases" -Directory -Name | Should -Be '1.0.0'
    }

    It 'has run every command that is safe here' {
        Assert-Complete @{
            '1 Make the server safe, block 1' = 'It opens a menu, and nobody is there to choose.'
            '6 Every month, block 1' = 'It restarts the build machine.'
        }
    }
}
