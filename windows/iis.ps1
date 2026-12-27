# Everything that touches the configuration of IIS: one application pool and one site for each service with TYPE=iis, both with
# its NAME. The other scripts start this one; you never have to. It always runs in Windows PowerShell 5.1, because PowerShell 7
# does not load the library of IIS reliably. It follows service.json and variables.env, which install.ps1 wrote.
param(
    [Parameter(Mandatory)][ValidateSet('look', 'set', 'remove', 'start', 'stop', 'state')][string]$Action,
    [string]$Name
)

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'checks.ps1')
Add-Type -Path "$System32\inetsrv\Microsoft.Web.Administration.dll"

function Invoke-Netsh([string[]]$Arguments) { return Invoke-Tool "$System32\netsh.exe" (@('http') + $Arguments) }

# What there is, for the checks before an installation.
function Get-Overview($Manager) {
    $modules = $Manager.GetApplicationHostConfiguration().GetSection('system.webServer/globalModules').GetCollection()
    return [pscustomobject]@{
        Modules = @($modules | ForEach-Object { "$($_.GetAttributeValue('name'))" })
        Pools = @($Manager.ApplicationPools | ForEach-Object { $_.Name })
        Sites = @($Manager.Sites | ForEach-Object {
                [pscustomobject]@{ Name = $_.Name; Bindings = @($_.Bindings | ForEach-Object { "$($_.Protocol) $($_.BindingInformation)" }) }
            })
    }
}

# Read for the version, write for the data, and nothing else. Not with icacls, which refuses the account of a pool that does
# not exist yet: IIS starts the pool as soon as it is there, and it has to find its rights then.
function Grant-SiteAccess($Plan) {
    $sid = [Security.Principal.SecurityIdentifier](Get-AccountSid $Plan.Account)
    $rights = @{ $Plan.SiteFolder = 'ReadAndExecute' }
    foreach ($path in $Plan.WritablePaths) { $rights[$path] = 'Modify' }
    foreach ($path in $rights.Keys) {
        $acl = [IO.Directory]::GetAccessControl($path, 'Access')
        $acl.SetAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, $rights[$path], 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
        [IO.Directory]::SetAccessControl($path, $acl)
    }
}

function Set-Attribute($Element, [hashtable]$Values) {
    foreach ($name in $Values.Keys) { $Element.SetAttributeValue($name, $Values[$name]) }
}

function Set-Pool($Manager, $Plan, [string[]]$Variables) {
    $pool = $Manager.ApplicationPools[$Plan.Name]
    if ($null -eq $pool) { $pool = $Manager.ApplicationPools.Add($Plan.Name) }
    # The defaults of IIS stop an application that nobody has used for 20 minutes, and restart it every 29 hours.
    Set-Attribute $pool @{
        managedRuntimeVersion = '' # .NET brings its own runtime. This is about the old .NET Framework.
        managedPipelineMode = 'Integrated'; enable32BitAppOnWin64 = $false; autoStart = $true; startMode = 'AlwaysRunning'
    }
    $process = $pool.GetChildElement('processModel')
    Set-Attribute $process @{
        idleTimeout = [TimeSpan]::Zero; shutdownTimeLimit = [TimeSpan]::FromSeconds($Plan.StopTimeout)
        loadUserProfile = $true; setProfileEnvironment = $true # ASP.NET Core keeps the keys of its cookies in the profile
    }
    $process.GetAttribute('userName').Delete()
    $process.GetAttribute('password').Delete()
    # A managed account comes without a password, because Windows takes care of it.
    if ($Plan.Account.EndsWith('$')) { Set-Attribute $process @{ identityType = 'SpecificUser'; userName = $Plan.Account } }
    else { Set-Attribute $process @{ identityType = 'ApplicationPoolIdentity' } }
    $restart = $pool.GetChildElement('recycling').GetChildElement('periodicRestart')
    Set-Attribute $restart @{ time = [TimeSpan]::Zero }
    $restart.GetCollection('schedule').Clear()

    # They end up in applicationHost.config, which only administrators can read. An application sees only its own.
    $collection = $pool.GetCollection('environmentVariables')
    $collection.Clear()
    $values = @{} # ignores case, as Windows does. The last one counts.
    foreach ($variable in $Variables) {
        $key, $value = $variable -split '=', 2
        $values[$key.Trim()] = $value
    }
    foreach ($key in $values.Keys) {
        $element = $collection.CreateElement('add')
        Set-Attribute $element @{ name = $key; value = $values[$key] }
        $null = $collection.Add($element)
    }
}

function Set-Site($Manager, $Plan) {
    $site = $Manager.Sites[$Plan.Name]
    if ($null -eq $site) { $site = $Manager.Sites.Add($Plan.Name, 'http', "*:80:$($Plan.HostName)", $Plan.SiteFolder) }
    Set-Attribute $site @{ serverAutoStart = $true }
    $bindings = $site.GetCollection('bindings')
    $bindings.Clear()
    $wanted = @(@{ protocol = 'http'; bindingInformation = "*:80:$($Plan.HostName)" })
    # sslFlags 1: the certificate belongs to the name, so that several sites can share port 443 (SNI).
    if ($Plan.Certificate) { $wanted += @{ protocol = 'https'; bindingInformation = "*:443:$($Plan.HostName)"; sslFlags = 1 } }
    foreach ($values in $wanted) {
        $binding = $bindings.CreateElement('binding')
        Set-Attribute $binding $values
        $null = $bindings.Add($binding)
    }
    $application = $site.Applications['/']
    $application.ApplicationPoolName = $Plan.Name
    $application.VirtualDirectories['/'].PhysicalPath = $Plan.SiteFolder
    Set-Attribute $application @{ preloadEnabled = $true }

    # IIS only redirects to HTTPS together with the header Strict-Transport-Security. Five minutes, so that a mistake with the
    # certificate does not lock anybody out for long. An application that is sure sends its own header.
    $https = [bool]$Plan.Certificate
    Set-Attribute $site.GetChildElement('hsts') @{ enabled = $https; 'max-age' = 300; redirectHttpToHttps = $https }

    # Otherwise files are read as IUSR, an account that all sites share. Empty means the account of the pool.
    $section = 'system.webServer/security/authentication/anonymousAuthentication'
    Set-Attribute $Manager.GetApplicationHostConfiguration().GetSection($section, $Plan.Name) @{ enabled = $true; userName = '' }
}

# The names that this site has a certificate for, before a change.
function Get-SiteHost($Manager, [string]$Name) {
    $site = $Manager.Sites[$Name]
    if ($null -eq $site) { return }
    foreach ($binding in $site.Bindings) { if ($binding.Protocol -eq 'https') { ($binding.BindingInformation -split ':')[-1] } }
}

# TLS 1.0 and 1.1 are off for this name, whatever the rest of the server allows.
function Set-Certificate($Plan) {
    $address = "hostnameport=$($Plan.HostName):443"
    # An update instead of delete and add: the old certificate stays when Windows does not accept the new one.
    $verb = if ((Invoke-Netsh 'show', 'sslcert', $address).Code -eq 0) { 'update' } else { 'add' }
    $result = Invoke-Netsh $verb, 'sslcert', $address, "certhash=$($Plan.Certificate)", 'appid={4dc3e181-e14b-4a21-b022-59fc669b0914}', 'certstorename=MY', 'disablelegacytls=enable'
    if ($result.Code -ne 0) { throw "Windows did not accept the certificate for $($Plan.HostName): $($result.Output)" }
}

function Remove-Certificate([string[]]$Names) {
    foreach ($hostName in $Names) {
        if ((Invoke-Netsh 'show', 'sslcert', "hostnameport=${hostName}:443").Code -ne 0) { continue }
        $result = Invoke-Netsh 'delete', 'sslcert', "hostnameport=${hostName}:443"
        if ($result.Code -ne 0) { throw "Windows did not remove the certificate for ${hostName}: $($result.Output)" }
    }
}

# Takes away what Grant-SiteAccess gave: an application pool that somebody creates later with this name would be the same account.
# Each version has got it on its own folder, and those are together in a folder named releases. Next to any other folder, there is
# nothing of this site. A managed account keeps its rights, because other services can use it too.
# The site is gone by now, so a folder that cannot be changed is no reason to stop: returns a note for each one.
function Revoke-SiteAccess($Plan) {
    if (-not $Plan.Account.StartsWith('IIS AppPool\')) { return }
    $sid = [Security.Principal.SecurityIdentifier](Get-AccountSid $Plan.Account)
    $parent = Split-Path $Plan.SiteFolder -Parent
    $versions = if ($parent -and (Split-Path $parent -Leaf) -eq 'releases') {
        Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
    }
    foreach ($path in @($Plan.SiteFolder) + $Plan.WritablePaths + $versions | Where-Object { $_ } | Sort-Object -Unique) {
        # The application could have put a link in the place of its folder.
        try {
            if (-not (Test-Path -LiteralPath $path) -or (Test-Link $path)) { continue }
            $acl = [IO.Directory]::GetAccessControl($path, 'Access')
            $rules = $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])
            if (@($rules | Where-Object { $_.IdentityReference -eq $sid })) {
                $acl.PurgeAccessRules($sid)
                [IO.Directory]::SetAccessControl($path, $acl)
            }
        } catch {
            # Not icacls: it does nothing, without an error, for an account that Windows does not know any more.
            $quoted = "'$($path.Replace("'", "''"))'"
            "$($Plan.Account) could still have rights on ${path}: $($_.Exception.GetBaseException().Message)`n    Take them away with: " +
            "`$acl = Get-Acl -LiteralPath $quoted; `$acl.PurgeAccessRules([Security.Principal.SecurityIdentifier]'$sid'); Set-Acl -LiteralPath $quoted `$acl"
        }
    }
}

# The state of the pool or the site. IIS needs a moment before it knows one that was just created, and answers with an error
# until then.
function Get-IisState([ValidateSet('ApplicationPools', 'Sites')][string]$Kind, [string]$Name) {
    for ($i = 0; $i -lt 20; $i++) {
        $manager = New-Object Microsoft.Web.Administration.ServerManager
        try {
            $item = $manager.$Kind[$Name]
            if ($null -eq $item) { return 'missing' }
            $state = "$($item.State)"
            if ($state -and $state -ne 'Unknown') { return $state }
        } catch { Write-Verbose "$_" } finally { $manager.Dispose() }
        Start-Sleep -Milliseconds 500
    }
    return 'unknown'
}

function Wait-PoolState([string]$Name, [string]$State, [int]$Seconds) {
    $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    while (($now = Get-IisState 'ApplicationPools' $Name) -ne $State) {
        if ([DateTime]::UtcNow -gt $end) { throw "the application pool $Name is '$now' after $Seconds seconds and not '$State'" }
        Start-Sleep -Milliseconds 500
    }
}

function Invoke-Action([string]$Action, [string]$Name) {
    $manager = New-Object Microsoft.Web.Administration.ServerManager
    switch ($Action) {
        'look' { return Get-Overview $manager }
        'set' {
            $plan = Get-InstalledPlan $Name
            $before = @(Get-SiteHost $manager $Name)
            Grant-SiteAccess $plan
            Set-Pool $manager $plan @(Read-EnvFile (Join-Path (Get-InstallFolder $Name) 'variables.env'))
            Set-Site $manager $plan
            $manager.CommitChanges()
            if ($plan.Certificate) { Set-Certificate $plan }
            Remove-Certificate @($before | Where-Object { -not $plan.Certificate -or $_ -ne $plan.HostName })
            return [pscustomobject]@{ SiteId = (New-Object Microsoft.Web.Administration.ServerManager).Sites[$Name].Id }
        }
        'remove' {
            $plan = Get-InstalledPlan $Name
            # Also the name from the plan, because a first try can have ended after the site was gone.
            $before = @(Get-SiteHost $manager $Name) + @(if ($plan.Certificate) { $plan.HostName }) | Sort-Object -Unique
            $site = $manager.Sites[$Name]
            if ($null -ne $site) { $site.Delete() }
            $pool = $manager.ApplicationPools[$Name]
            if ($null -ne $pool) { $pool.Delete() }
            $config = $manager.GetApplicationHostConfiguration()
            if (@($config.GetLocationPaths()) -contains $Name) { $config.RemoveLocationPath($Name) }
            $manager.CommitChanges()
            Remove-Certificate $before
            return [pscustomobject]@{ Notes = @(Revoke-SiteAccess $plan) }
        }
        'start' {
            if ((Get-IisState 'Sites' $Name) -eq 'Stopped') { $null = $manager.Sites[$Name].Start() }
            if ((Get-IisState 'ApplicationPools' $Name) -eq 'Stopped') { $null = $manager.ApplicationPools[$Name].Start() }
            Wait-PoolState $Name 'Started' 30
        }
        # Only the pool. Visitors get the error 503 until it runs again. Without the site, they would see another one.
        'stop' {
            $state = Get-IisState 'ApplicationPools' $Name
            if ('missing', 'Stopped' -contains $state) { return }
            if ($state -ne 'Stopping') { $null = $manager.ApplicationPools[$Name].Stop() }
            Wait-PoolState $Name 'Stopped' ((Get-InstalledPlan $Name).StopTimeout + 20)
        }
        'state' {
            $state = Get-IisState 'ApplicationPools' $Name
            $site = Get-IisState 'Sites' $Name
            if ($state -eq 'Started') { $state = $site }
            $pool = $manager.ApplicationPools[$Name]
            $process = if ($null -ne $pool) { $pool.GetChildElement('processModel') }
            return [pscustomobject]@{
                State = $(if ($state -eq 'Started') { 'running' } else { $state.ToLowerInvariant() })
                Identity = $(if ($process) { "$($process.GetAttributeValue('identityType'))" } else { '' }) # a number, 4 is the identity of the pool
                UserName = $(if ($process) { "$($process.GetAttributeValue('userName'))" } else { '' })
            }
        }
    }
}

if ($Action -ne 'look' -and -not (Test-Name $Name)) { throw 'iis.ps1 needs the name of a service.' }
try {
    $result = Invoke-Action $Action $Name
    if ($result) { $result | ConvertTo-Json -Depth 5 -Compress }
} catch {
    Write-Output $_.Exception.GetBaseException().Message
    exit 1
}
exit 0
