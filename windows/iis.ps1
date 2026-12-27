# Everything that touches the configuration of IIS: one application pool and one site for each service with TYPE=iis, both with
# its NAME. The other scripts start this one; you never have to. It always runs in Windows PowerShell 5.1, because PowerShell 7
# does not load the library of IIS reliably. It follows service.json and variables.env, which install.ps1 wrote.
param(
    [Parameter(Mandatory)][ValidateSet('look', 'set', 'remove', 'start', 'stop', 'state')][string]$Action,
    [string]$Name
)

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'checks.ps1')
Add-Type -Path (Join-Path $env:SystemRoot 'System32\inetsrv\Microsoft.Web.Administration.dll')

$AnonymousSection = 'system.webServer/security/authentication/anonymousAuthentication'

function Invoke-Netsh([string[]]$Arguments) { return Invoke-Tool (Join-Path $env:SystemRoot 'System32\netsh.exe') (@('http') + $Arguments) }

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
    $sid = [System.Security.Principal.SecurityIdentifier](Get-AccountSid $Plan.Account)
    $rights = @{ $Plan.SiteFolder = 'ReadAndExecute' }
    foreach ($path in $Plan.WritablePaths) { $rights[$path] = 'Modify' }
    foreach ($path in $rights.Keys) {
        $acl = [System.IO.Directory]::GetAccessControl($path, 'Access')
        $acl.SetAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $rights[$path], 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
        [System.IO.Directory]::SetAccessControl($path, $acl)
    }
}

function Set-Pool($Manager, $Plan, [string[]]$Variables) {
    $pool = $Manager.ApplicationPools[$Plan.Name]
    if ($null -eq $pool) { $pool = $Manager.ApplicationPools.Add($Plan.Name) }
    $pool.SetAttributeValue('managedRuntimeVersion', '') # .NET brings its own runtime. This is about the old .NET Framework.
    $pool.SetAttributeValue('managedPipelineMode', 'Integrated')
    $pool.SetAttributeValue('enable32BitAppOnWin64', $false)
    $pool.SetAttributeValue('autoStart', $true)
    # The defaults of IIS stop an application that nobody has used for 20 minutes, and restart it every 29 hours.
    $pool.SetAttributeValue('startMode', 'AlwaysRunning')
    $process = $pool.GetChildElement('processModel')
    $process.SetAttributeValue('idleTimeout', [TimeSpan]::Zero)
    $process.SetAttributeValue('shutdownTimeLimit', [TimeSpan]::FromSeconds($Plan.StopTimeout))
    $process.SetAttributeValue('loadUserProfile', $true) # ASP.NET Core keeps the keys of its cookies in the profile
    $process.SetAttributeValue('setProfileEnvironment', $true)
    $process.GetAttribute('userName').Delete()
    $process.GetAttribute('password').Delete()
    if ($Plan.Account.EndsWith('$')) {
        # Without a password, because Windows takes care of the one of a managed account.
        $process.SetAttributeValue('identityType', 'SpecificUser')
        $process.SetAttributeValue('userName', $Plan.Account)
    } else {
        $process.SetAttributeValue('identityType', 'ApplicationPoolIdentity')
    }
    $restart = $pool.GetChildElement('recycling').GetChildElement('periodicRestart')
    $restart.SetAttributeValue('time', [TimeSpan]::Zero)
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
        $element.SetAttributeValue('name', $key)
        $element.SetAttributeValue('value', $values[$key])
        $null = $collection.Add($element)
    }
}

function Set-Site($Manager, $Plan) {
    $site = $Manager.Sites[$Plan.Name]
    if ($null -eq $site) { $site = $Manager.Sites.Add($Plan.Name, 'http', "*:80:$($Plan.HostName)", $Plan.SiteFolder) }
    $site.SetAttributeValue('serverAutoStart', $true)
    $bindings = $site.GetCollection('bindings')
    $bindings.Clear()
    foreach ($protocol in @('http') + @(if ($Plan.Certificate) { 'https' })) {
        $binding = $bindings.CreateElement('binding')
        $binding.SetAttributeValue('protocol', $protocol)
        $binding.SetAttributeValue('bindingInformation', "*:$(if ($protocol -eq 'https') { 443 } else { 80 }):$($Plan.HostName)")
        # The certificate belongs to the name, so that several sites can share port 443 (SNI).
        if ($protocol -eq 'https') { $binding.SetAttributeValue('sslFlags', 1) }
        $null = $bindings.Add($binding)
    }
    $application = $site.Applications['/']
    $application.ApplicationPoolName = $Plan.Name
    $application.VirtualDirectories['/'].PhysicalPath = $Plan.SiteFolder
    $application.SetAttributeValue('preloadEnabled', $true)

    # IIS only redirects to HTTPS together with the header Strict-Transport-Security. Five minutes, so that a mistake with the
    # certificate does not lock anybody out for long. An application that is sure sends its own header.
    $hsts = $site.GetChildElement('hsts')
    $hsts.SetAttributeValue('enabled', [bool]$Plan.Certificate)
    $hsts.SetAttributeValue('max-age', 300)
    $hsts.SetAttributeValue('redirectHttpToHttps', [bool]$Plan.Certificate)

    # Otherwise files are read as IUSR, an account that all sites share. Empty means the account of the pool.
    $anonymous = $Manager.GetApplicationHostConfiguration().GetSection($AnonymousSection, $Plan.Name)
    $anonymous.SetAttributeValue('enabled', $true)
    $anonymous.SetAttributeValue('userName', '')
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
    $sid = [System.Security.Principal.SecurityIdentifier](Get-AccountSid $Plan.Account)
    $parent = Split-Path $Plan.SiteFolder -Parent
    $versions = if ($parent -and (Split-Path $parent -Leaf) -eq 'releases') {
        Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
    }
    foreach ($path in @($Plan.SiteFolder) + $Plan.WritablePaths + $versions | Where-Object { $_ } | Sort-Object -Unique) {
        # The application could have put a link in the place of its folder.
        try {
            if (-not (Test-Path -LiteralPath $path) -or (Test-Link $path)) { continue }
            $acl = [System.IO.Directory]::GetAccessControl($path, 'Access')
            $rules = $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
            if (@($rules | Where-Object { $_.IdentityReference -eq $sid })) {
                $acl.PurgeAccessRules($sid)
                [System.IO.Directory]::SetAccessControl($path, $acl)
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
            $folder = Get-InstallFolder $Name
            $plan = Read-Plan (Join-Path $folder 'service.json')
            $before = @(Get-SiteHost $manager $Name)
            Grant-SiteAccess $plan
            Set-Pool $manager $plan @(Read-EnvFile (Join-Path $folder 'variables.env'))
            Set-Site $manager $plan
            $manager.CommitChanges()
            if ($plan.Certificate) { Set-Certificate $plan }
            Remove-Certificate @($before | Where-Object { -not $plan.Certificate -or $_ -ne $plan.HostName })
            return [pscustomobject]@{ SiteId = (New-Object Microsoft.Web.Administration.ServerManager).Sites[$Name].Id }
        }
        'remove' {
            $plan = Read-Plan (Join-Path (Get-InstallFolder $Name) 'service.json')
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
            Wait-PoolState $Name 'Stopped' ((Read-Plan (Join-Path (Get-InstallFolder $Name) 'service.json')).StopTimeout + 20)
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

if ($Action -ne 'look' -and $Name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') { throw 'iis.ps1 needs the name of a service.' }
try {
    $result = Invoke-Action $Action $Name
    if ($result) { $result | ConvertTo-Json -Depth 5 -Compress }
} catch {
    Write-Output $_.Exception.GetBaseException().Message
    exit 1
}
exit 0
