# What install.ps1 checks before it changes anything, and audit.ps1 looks at again later. Changes nothing, except that a
# missing Docker image is downloaded. Needs lib.ps1. install.ps1 sets $Credential.

# Names of these accounts differ between the languages of Windows, their SIDs do not.
$BuiltinSids = @{
    'SYSTEM' = 'S-1-5-18'; 'LocalSystem' = 'S-1-5-18'; 'NT AUTHORITY\SYSTEM' = 'S-1-5-18'
    'LOCAL SERVICE' = 'S-1-5-19'; 'NT AUTHORITY\LOCAL SERVICE' = 'S-1-5-19'
    'NETWORK SERVICE' = 'S-1-5-20'; 'NT AUTHORITY\NETWORK SERVICE' = 'S-1-5-20'
}

# The accounts, apart from administrators and Windows itself, that hold one of these rights on a path, as SIDs.
function Get-ForeignSid([string]$Path, [int]$Rights, [string[]]$Allowed, [switch]$OnlyThisFolder) {
    $trustedInstaller = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    $trusted = @('S-1-5-32-544', 'S-1-5-18', 'S-1-3-0', $trustedInstaller, [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) + $Allowed
    $sidType = [System.Security.Principal.SecurityIdentifier]
    $acl = Get-Acl -LiteralPath $Path
    $sids = @($acl.GetOwner($sidType).Value) # the owner can always change the rights
    foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
        if ("$($rule.AccessControlType)" -ne 'Allow' -or ([int]$rule.FileSystemRights -band $Rights) -eq 0) { continue }
        if ($OnlyThisFolder -and "$($rule.PropagationFlags)" -match 'InheritOnly') { continue }
        $sids += $rule.IdentityReference.Value
    }
    return $sids | Where-Object { $trusted -notcontains $_ } | Sort-Object -Unique
}

# The same with their names
function Get-ForeignRight([string]$Path, [int]$Rights, [string[]]$Allowed, [switch]$OnlyThisFolder) {
    foreach ($sid in Get-ForeignSid $Path $Rights $Allowed -OnlyThisFolder:$OnlyThisFolder) { Get-AccountName $sid }
}

function Get-AccountName([string]$Sid) {
    try { return ([System.Security.Principal.SecurityIdentifier]$Sid).Translate([System.Security.Principal.NTAccount]).Value } catch { return $Sid }
}

# Whoever can change these files decides what the service runs, for Docker with the rights of SYSTEM.
function Assert-FolderSafety($Plan) {
    $rights = [System.Security.AccessControl.FileSystemRights]
    $replace = [int]$rights::Delete -bor [int]$rights::DeleteSubdirectoriesAndFiles -bor [int]$rights::ChangePermissions -bor [int]$rights::TakeOwnership
    $write = $replace -bor [int]$rights::WriteData -bor [int]$rights::AppendData -bor 0x40000000 -bor 0x10000000 # GENERIC_WRITE, GENERIC_ALL
    $paths = @(@($Plan.Folder, $Plan.WorkingFolder, $Plan.SiteFolder) + $Plan.ReadFiles + $Plan.Program | Where-Object { $_ } | Sort-Object -Unique)
    $problems = [ordered]@{}
    foreach ($path in $paths) {
        foreach ($name in Get-ForeignRight $path $write) { $problems["  $path  <-  $name"] = $path }
    }
    # With these rights on a folder above, somebody could put something else in the place of the file.
    foreach ($path in $paths) {
        $parent = Split-Path $path -Parent
        while ($parent -and (Split-Path $parent -Parent)) {
            if ($paths -notcontains $parent) {
                foreach ($name in Get-ForeignRight $parent $replace -OnlyThisFolder) { $problems["  $parent  <-  $name"] = $parent }
            }
            $parent = Split-Path $parent -Parent
        }
    }
    if ($problems.Count -eq 0) { return }
    $message = @('Other users can change what this service runs:') + @($problems.Keys)
    if (@($problems.Values | Where-Object { "$_\".StartsWith("$($Plan.Folder)\", [StringComparison]::OrdinalIgnoreCase) })) {
        $message += @(
            '  A folder directly below C:\ gives every user write access. Move the application below C:\Program Files,'
            '  or let only administrators change it:'
            "    icacls `"$($Plan.Folder)`" /inheritance:r /grant:r `"*S-1-5-32-544:(OI)(CI)F`" `"*S-1-5-18:(OI)(CI)F`" /T"
            "    icacls `"$($Plan.Folder)`" /setowner `"*S-1-5-32-544`" /T")
    } else {
        $message += '  Take these rights away, or use a program below C:\Program Files, where only administrators can write.'
    }
    Stop-Check ($message -join "`n")
}

$ReadRights = [int][System.Security.AccessControl.FileSystemRights]::ReadData -bor 0x80000000 -bor 0x10000000 # GENERIC_READ, GENERIC_ALL

# Who can read a file or folder and is a group that every user of the server is in: everybody, whoever has signed in, whoever sits in front
# of it, the users, the users of the domain. A single account does not count, because another service can need the same folder.
# -Own leaves out what comes from the folder above.
function Get-WideReader([string]$Path, [switch]$Own) {
    $sids = foreach ($rule in (Get-Acl -LiteralPath $Path).GetAccessRules($true, -not $Own, [System.Security.Principal.SecurityIdentifier])) {
        $sid = $rule.IdentityReference.Value
        if ("$($rule.AccessControlType)" -eq 'Allow' -and ([int]$rule.FileSystemRights -band $ReadRights) -ne 0 -and
            ('S-1-1-0', 'S-1-5-11', 'S-1-5-4', 'S-1-5-32-545' -contains $sid -or $sid -match '\AS-1-5-21-.+-513\z')) { $sid }
    }
    return $sids | Sort-Object -Unique
}

# What icacls.exe needs so that only administrators, the system, and accounts with a right of their own can open a folder.
function Get-CloseArgument([string]$Folder) {
    $wide = @(Get-WideReader $Folder -Own)
    return @($Folder, '/inheritance:r') + @(if ($wide) { '/remove:g'; $wide | ForEach-Object { "*$_" } }) + @('/grant:r', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
}

# Who can read the file with the secrets, apart from administrators and the service, and the commands that change that.
function Get-SecretReader($Plan) {
    if (-not $Plan.SecretFile -or -not (Test-Path -LiteralPath $Plan.SecretFile)) { return }
    # The installer reads it for IIS and Docker, so their account does not need it.
    $sid = if ($Plan.Type -eq 'program') { Get-AccountSid $Plan.Account } else { 'S-1-5-18' }
    $readers = @(Get-ForeignSid $Plan.SecretFile $ReadRights @($sid))
    if (-not $readers) { return }
    $account = if ($sid -eq 'S-1-5-18') { '' } else { " `"*${sid}:R`"" }
    # /inheritance:r only takes away what comes from the folder above. A right on the file itself has to be named.
    $remove = @($readers | ForEach-Object { "`"*$_`"" }) -join ' '
    $commands = @("icacls `"$($Plan.SecretFile)`" /inheritance:r /remove:g $remove /grant:r `"*S-1-5-32-544:F`" `"*S-1-5-18:F`"$account")
    # The owner can always give the rights back.
    if ($readers -contains (Get-Acl -LiteralPath $Plan.SecretFile).GetOwner([System.Security.Principal.SecurityIdentifier]).Value) {
        $commands += "icacls `"$($Plan.SecretFile)`" /setowner `"*S-1-5-32-544`""
    }
    return [pscustomobject]@{ Names = @($readers | ForEach-Object { Get-AccountName $_ }) -join ', '; Commands = $commands }
}

function Show-SecretNote($Plan) {
    $readers = Get-SecretReader $Plan
    if (-not $readers) { return }
    Write-Host "NOTE: these accounts can read $($Plan.SecretFile): $($readers.Names). If it holds secrets, run:"
    foreach ($command in $readers.Commands) { Write-Host "  $command" }
}

# Whether an account can read a file. Yes also when nobody can tell: it could be a member of a group that is named there.
function Test-CanRead([string]$File, [string]$Sid) {
    # Everyone, local, batch, service, signed in, users
    $groups = 'S-1-1-0', 'S-1-2-0', 'S-1-5-3', 'S-1-5-6', 'S-1-5-11', 'S-1-5-32-545'
    $allowed = $false
    foreach ($rule in (Get-Acl -LiteralPath $File).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
        if (([int]$rule.FileSystemRights -band $ReadRights) -eq 0) { continue }
        $who = $rule.IdentityReference.Value
        if ($who -eq $Sid -or $groups -contains $who) {
            if ("$($rule.AccessControlType)" -eq 'Deny') { return $false }
            $allowed = $true
        } elseif ($who -eq 'S-1-5-32-544') {
            $members = @(try { Get-LocalGroupMember -SID $who -ErrorAction Stop | ForEach-Object { $_.SID.Value } } catch { Write-Verbose "$_" })
            if ($members -contains $Sid) { $allowed = $true }
        } elseif ($who -match '^S-1-5-21-' -and $who -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) { $allowed = $true }
    }
    return $allowed
}

# A program reads ENV_FILE itself, with its own account. The file from "new" is closed for everybody but LOCAL SERVICE, so
# another ACCOUNT would only fail at its start. The installer opens the folder, but that does not reach a file that is closed.
function Assert-SecretAccess($Plan) {
    if ($Plan.Type -ne 'program' -or -not $Plan.SecretFile) { return }
    $sid = Get-AccountSid $Plan.Account
    if ($sid -eq 'S-1-5-18') { return }
    $path = $Plan.SecretFile
    while ($path -and -not (Get-Acl -LiteralPath $path).AreAccessRulesProtected) {
        $path = Split-Path $path -Parent
        if ($path -eq $Plan.Folder -or $path -eq $Plan.WorkingFolder) { return }
    }
    if (Test-CanRead $Plan.SecretFile $sid) { return }
    Stop-Check "$($Plan.Account) cannot read $($Plan.SecretFile), so the service could not start. Run:`n  icacls `"$($Plan.SecretFile)`" /grant `"*${sid}:R`""
}

# The service account can write to these folders, so it could replace one of them with a link. The rights that it gets
# there would then open the folder behind the link.
function Assert-NoLink($Plan) {
    foreach ($path in @(Get-LogFolder $Plan.Name) + $Plan.WritablePaths) {
        $folder = $path
        while ($folder) {
            if (Test-Link $folder) {
                Stop-Check "$folder is a link to another folder. Name the real folder. If nobody here created the link, the service did: find out why."
            }
            # A folder above is only of interest when the account can write there too.
            $folder = Split-Path $folder -Parent
            if (-not @($Plan.WritablePaths | Where-Object { "$folder\".StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) })) { break }
        }
    }
}

# Windows itself keeps the passwords of its own accounts and of managed service accounts.
function Test-PasswordAccount($Plan) {
    return -not ($BuiltinSids.ContainsKey($Plan.Account) -or "NT SERVICE\$($Plan.Name)", "IIS AppPool\$($Plan.Name)" -contains $Plan.Account -or $Plan.Account.EndsWith('$'))
}

# Tries the kind of login that the service will need. Returns why Windows refuses it, or nothing. After the old version was
# stopped, it is too late to find out.
function Test-Password([pscredential]$Login, [bool]$Native) {
    $user = $Login.GetNetworkCredential()
    try {
        $logon = Add-Type -PassThru -Name Logon -Namespace Ptk -MemberDefinition @'
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
public static int Try(string user, string domain, string password, int type) {
    IntPtr token;
    if (!LogonUser(user, domain, password, type, 0, out token)) return Marshal.GetLastWin32Error();
    CloseHandle(token);
    return 0;
}
'@
        $domain = if ($user.UserName.Contains('@')) { $null } elseif ('', '.' -contains $user.Domain) { $env:COMPUTERNAME } else { $user.Domain }
        $code = $logon::Try($user.UserName, $domain, $user.Password, $(if ($Native) { 5 } else { 4 })) # LOGON32_LOGON_SERVICE, _BATCH
    } catch { return } # compiled code is not allowed on this computer, so Windows decides later
    # Wrong, not at this time, expired, account disabled, must be changed, account locked. Other codes are not about it.
    if (1326, 1328, 1330, 1331, 1907, 1909 -contains $code) { return "Windows does not accept the password: $((New-Object System.ComponentModel.Win32Exception $code).Message)" }
    if ($code -eq 1385) {
        $right = if ($Native) { 'Log on as a service' } else { 'Log on as a batch job' }
        return "The account lacks the right '$right'. Grant it in secpol.msc, Local Policies, User Rights Assignment, or in a group policy."
    }
}

function Assert-Account($Plan, $Old) {
    $sid = ''
    if ($Plan.Account -ne "NT SERVICE\$($Plan.Name)") {
        try { $sid = Get-AccountSid $Plan.Account } catch {
            Stop-Check "ACCOUNT $($Plan.Account) does not exist on Windows. For a value that is only meant for Linux, write LINUX_ACCOUNT."
        }
    }
    if (-not (Test-PasswordAccount $Plan)) {
        if ($Credential) { Stop-Check "The service runs as $($Plan.Account), which needs no password. Leave -Credential out, or name the other account with ACCOUNT." }
    } else {
        if (-not $Credential) {
            Stop-Check "ACCOUNT $($Plan.Account) needs its password. Run install.ps1 with: -Credential (Get-Credential '$($Plan.Account)')"
        }
        $given = try { Get-AccountSid $Credential.UserName } catch { '' }
        if ($given -ne $sid) { Stop-Check "-Credential is for $($Credential.UserName), but ACCOUNT is $($Plan.Account)." }
        $refusal = Test-Password $Credential $Plan.Native
        if ($refusal) { Stop-Check "ACCOUNT $($Plan.Account): $refusal" }
    }
    # Putting the old version back would need the password of the old account.
    if ($Old -and $Old.Account -ne $Plan.Account -and (Test-PasswordAccount $Old)) {
        Stop-Check "ACCOUNT changes from $($Old.Account) to $($Plan.Account). Run uninstall.ps1 first, then install.ps1 again. No data is deleted."
    }
}

function Assert-Docker($Plan) {
    $environment = Get-DockerEnvironment $Plan
    if ($Plan.Type -eq 'docker') {
        $labels = Invoke-Tool $Plan.Program @('container', 'inspect', '--format', '{{json .Config.Labels}}', $Plan.Name) $environment
        if ($labels.Code -eq 0) {
            $label = ($labels.Output | ConvertFrom-Json).PSObject.Properties[$PtkLabel]
            if (-not $label -or $label.Value -ne $Plan.Name) {
                Stop-Check ("A container named $($Plan.Name) already exists, and this toolkit did not create it. Remove it with: docker rm -f $($Plan.Name)`n" +
                    '  (data inside the container is lost, volumes are kept) or choose another NAME.')
            }
        }
        if ((Invoke-Tool $Plan.Program @('image', 'inspect', $Plan.Image) $environment).Code -ne 0) {
            Write-Host "Downloading $($Plan.Image)"
            $pull = Invoke-Tool $Plan.Program @('pull', '--quiet', $Plan.Image) $environment
            if ($pull.Code -ne 0) { Stop-Check "The image $($Plan.Image) is not on this computer and could not be downloaded: $($pull.Error)" }
        }
        $user = (Invoke-Tool $Plan.Program @('image', 'inspect', '--format', '{{.Config.User}}', $Plan.Image) $environment).Output.Trim()
        if ($user -match '^(|0|root|ContainerAdministrator)(:.*)?$' -and -not ($Plan.Arguments -match '^(--user=|-u|--cap-drop=ALL$)')) {
            Write-Host "NOTE: the image $($Plan.Image) starts as root or ContainerAdministrator. Safer, when the application allows it: an image"
            Write-Host '  that does not, or DOCKER_OPTION=--user=ContainerUser. See docs/hardening.md'
        }
        return
    }
    $compose = Invoke-Tool $Plan.Program (@($Plan.ComposeArguments) + @('config', '--quiet')) $environment
    if ($compose.Code -ne 0) { Stop-Check "Docker Compose does not accept the project: $($compose.Error)" }
    if (-not (Get-InstalledPlan $Plan.Name)) {
        $others = Invoke-Tool $Plan.Program @('ps', '--all', '--quiet', '--filter', "label=com.docker.compose.project=$($Plan.Name)") $environment
        if ($others.Output) {
            Stop-Check "A Compose project named $($Plan.Name) already exists, and this toolkit did not start it. Stop it with: docker compose -p $($Plan.Name) down"
        }
    }
    $pull = Invoke-Tool $Plan.Program (@($Plan.ComposeArguments) + @('pull', '--quiet', '--policy', 'missing', '--ignore-buildable')) $environment
    if ($pull.Code -ne 0) { Stop-Check "The images of the project could not be downloaded: $($pull.Error)" }
}

# The command that installs features of IIS. A server and Windows 11 have different ones.
$IisFeatures = [ordered]@{
    'Web-Server' = 'IIS-WebServerRole'; 'Web-Default-Doc' = 'IIS-DefaultDocument'; 'Web-Static-Content' = 'IIS-StaticContent'; 'Web-Http-Errors' = 'IIS-HttpErrors'
    'Web-AppInit' = 'IIS-ApplicationInit'; 'Web-WebSockets' = 'IIS-WebSockets'; 'Web-Mgmt-Console' = 'IIS-ManagementConsole'
}
function Get-FeatureCommand([string[]]$Names = @($IisFeatures.Keys)) {
    if ((Get-CimInstance Win32_OperatingSystem).ProductType -ne 1) { return "Install-WindowsFeature $($Names -join ', ')" }
    return "Enable-WindowsOptionalFeature -Online -All -FeatureName $(@($Names | ForEach-Object { $IisFeatures[$_] }) -join ', ')"
}

function Stop-WithoutFeature([string]$Problem) { Stop-Check "$Problem Run this in Windows PowerShell:`n  $(Get-FeatureCommand)" }

function Assert-Certificate($Plan) {
    $certificate = Get-Item "Cert:\LocalMachine\My\$($Plan.Certificate)" -ErrorAction SilentlyContinue
    if (-not $certificate) { Stop-Check "There is no certificate $($Plan.Certificate) in Cert:\LocalMachine\My. This lists them: Get-ChildItem Cert:\LocalMachine\My" }
    if (-not $certificate.HasPrivateKey) { Stop-Check "The certificate $($Plan.Certificate) has no private key. Import the .pfx file, not the .cer file." }
    if ($certificate.NotAfter -lt [DateTime]::Now) { Stop-Check "The certificate $($Plan.Certificate) ended on $($certificate.NotAfter.ToString('yyyy-MM-dd'))." }
    # *.example.com is good for one name in front of the dot.
    $names = @($certificate.DnsNameList | ForEach-Object { $_.Punycode })
    if (-not @($names | Where-Object { $_ -eq $Plan.HostName -or ($_ -like '`*.*' -and $_.Substring(1) -eq ($Plan.HostName -replace '^[^.]+')) })) {
        # Old certificates have only a subject, which browsers do not look at.
        $for = if ($names) { $names -join ', ' } else { "$($certificate.Subject), without a DNS name," }
        Write-Host "NOTE: the certificate is for $for and not for $($Plan.HostName). Browsers will show a warning."
    }
}

function Assert-WebServer($Plan, $Old) {
    if ([Environment]::OSVersion.Version.Build -lt 17763) { Stop-Check 'TYPE=iis needs Windows Server 2019 or later: older ones cannot redirect to HTTPS or switch old TLS versions off for one site.' }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\inetsrv\Microsoft.Web.Administration.dll'))) { Stop-WithoutFeature 'IIS is not installed.' }
    foreach ($service in 'WAS', 'W3SVC') {
        $found = Get-Service -Name $service -ErrorAction SilentlyContinue
        if (-not $found) { Stop-WithoutFeature "IIS is not installed completely: the service $service is missing." }
        if ("$($found.Status)" -ne 'Running') { Stop-Check 'IIS does not run. Start it with: Start-Service W3SVC' }
    }
    $iis = Invoke-IisTool 'look'
    if ($iis.Modules -notcontains 'ApplicationInitializationModule') { Stop-WithoutFeature 'IIS lacks the feature Application Initialization, which starts the application before the first visitor comes.' }
    if (-not $Plan.AspNetCore) {
        if ($iis.Modules -notcontains 'StaticFileModule') { Stop-WithoutFeature 'IIS lacks the feature Static Content.' }
        if ($iis.Modules -notcontains 'DefaultDocumentModule') { Stop-WithoutFeature 'IIS lacks the feature Default Document, which finds index.html.' }
    }
    if ($Plan.AspNetCore) {
        if ($iis.Modules -notcontains 'AspNetCoreModuleV2') {
            Stop-Check ("IIS lacks the ASP.NET Core Module. Install the .NET Hosting Bundle in the version of the application, and restart IIS:`n" +
                "  https://dotnet.microsoft.com/download/dotnet, `"Hosting Bundle`". Then: net stop was /y; net start w3svc`n" +
                '  If it was installed before IIS, run its installer again and choose Repair.')
        }
        if ($iis.Modules -notcontains 'WebSocketModule') { Write-Host "NOTE: IIS has no WebSockets. SignalR and Blazor Server need them: $(Get-FeatureCommand 'Web-WebSockets')" }
    }
    if ($Plan.Rewrite -and $iis.Modules -notcontains 'RewriteModule') {
        Stop-Check "web.config has rules for the module URL Rewrite, which is not installed: https://www.iis.net/downloads/microsoft/url-rewrite"
    }
    # Not a reason to stop: the site works, only its own pages for errors do not come.
    if ($Plan.ErrorPages -and $iis.Modules -notcontains 'CustomErrorModule') {
        Write-Host "NOTE: web.config has pages for errors (httpErrors), and IIS lacks the feature for them: $(Get-FeatureCommand 'Web-Http-Errors')"
    }
    if ($Plan.Certificate) { Assert-Certificate $Plan }

    # Only what service.json knows is ours.
    if (-not $Old) {
        if (@($iis.Sites | ForEach-Object { $_.Name }) -contains $Plan.Name) { Stop-Check "IIS has a site named $($Plan.Name) already, and this toolkit did not create it. Choose another NAME." }
        if ($iis.Pools -contains $Plan.Name) { Stop-Check "IIS has an application pool named $($Plan.Name) already, and this toolkit did not create it. Choose another NAME." }
    }
    $ports = @(80) + @(if ($Plan.Certificate) { 443 })
    foreach ($site in $iis.Sites | Where-Object { $_.Name -ne $Plan.Name }) {
        foreach ($binding in $site.Bindings) {
            if ($binding -match '^https? .*:(\d+):([^:]*)$' -and $ports -contains [int]$Matches[1] -and $Matches[2] -eq $Plan.HostName) {
                Stop-Check ("The site $($site.Name) of IIS answers for $($Plan.HostName) already. Choose another HOST_NAME, or remove that site when nobody needs it:`n" +
                    "  & `"`$env:SystemRoot\System32\inetsrv\appcmd.exe`" delete site `"$($site.Name)`"")
            }
        }
    }
    foreach ($port in $ports) {
        # IIS listens in the kernel, which is process 4.
        foreach ($listener in @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $_.OwningProcess -ne 4 -and $_.LocalAddress -in '0.0.0.0', '::', '127.0.0.1' })) {
            $process = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
            if (-not $process) { continue } # it has ended since then
            Stop-Check "Port $port is in use by $($process.ProcessName) (process $($process.Id)), so IIS cannot use it."
        }
    }
    # Without a certificate, the site leaves port 443 alone, and whoever has one there.
    $ours = $Old -and $Old.Certificate -and $Old.HostName -eq $Plan.HostName
    if ($Plan.Certificate -and -not $ours) {
        $address = "hostnameport=$($Plan.HostName):443"
        if ((Invoke-Tool (Join-Path $env:SystemRoot 'System32\netsh.exe') @('http', 'show', 'sslcert', $address)).Code -eq 0) {
            Stop-Check "Windows has a certificate for $($Plan.HostName):443 already, and this toolkit did not set it. When nobody needs it: netsh http delete sslcert $address"
        }
    }
}

function Assert-Installed($Plan, $Old) {
    if (-not $Old) {
        if ($Plan.Native -and (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue)) {
            Stop-Check "A service named $($Plan.Name) already exists, and this toolkit did not create it. Choose another NAME."
        }
    } elseif ($Old.Type -ne $Plan.Type -and 'iis' -in $Old.Type, $Plan.Type) {
        Stop-Check "TYPE changes from $($Old.Type) to $($Plan.Type). Run uninstall.ps1 first, then install.ps1 again. No data is deleted."
    } elseif ($Old.Native -ne $Plan.Native) {
        Stop-Check "NATIVE_SERVICE changed. Run uninstall.ps1 first, then install.ps1 again. No data is deleted."
    }
}

function Get-AccountSid([string]$Account) {
    if ($BuiltinSids.ContainsKey($Account)) { return $BuiltinSids[$Account] }
    # Windows knows the account of an application pool only after IIS has created the pool. Its number comes from the name.
    if ($Account -match '^IIS AppPool\\(.+)$') {
        $sha = [System.Security.Cryptography.SHA1]::Create()
        $hash = $sha.ComputeHash([System.Text.Encoding]::Unicode.GetBytes($Matches[1].ToLowerInvariant()))
        return 'S-1-5-82-' + ((0..4 | ForEach-Object { [BitConverter]::ToUInt32($hash, 4 * $_) }) -join '-')
    }
    return ([System.Security.Principal.NTAccount]$Account).Translate([System.Security.Principal.SecurityIdentifier]).Value
}
