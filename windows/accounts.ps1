# The accounts of services and their rights. Shared by install.ps1, uninstall.ps1 and the scripts in by-hand\windows. Needs lib.ps1 and
# checks.ps1. NOTE: ASCII only, see lib.ps1.

# ---- Rights on files

function Invoke-AccessTool([string[]]$Arguments) {
    $result = Invoke-Tool "$System32\icacls.exe" $Arguments
    if ($result.Code -ne 0) { throw "icacls $($Arguments -join ' ') failed: $($result.Error) $($result.Output)" }
}

# /L: if the path is a link after all, its own rights change and not those of the folder behind it.
function Grant-Access([string]$Path, [string]$Right, [string]$Sid) {
    Invoke-AccessTool @($Path, '/grant:r', "*${Sid}:(OI)(CI)$Right", '/L')
}

# What the account has to read, besides the program itself.
function Get-ReadFolder($Plan) {
    if ($Plan.Type -eq 'iis') { return $Plan.SiteFolder }
    $Plan.Folder
    $working = Get-PlanValue $Plan 'WorkingFolder' $Plan.Folder
    if (-not (Test-Inside $working $Plan.Folder)) { $working }
}

# Takes the rights of an account away when the next version runs as another one, or when there is none.
function Revoke-Access($Plan, $Next) {
    try { $sid = Get-PlanSid $Plan } catch { return }
    if (-not $sid -or $sid -eq 'S-1-5-18' -or ($Next -and (Get-PlanSid $Next) -eq $sid)) { return } # it is gone, the system, or stays
    $paths = @((Get-InstallFolder $Plan.Name), (Get-LogFolder $Plan.Name)) + $Plan.WritablePaths
    # The folders of the application, unless another service with this account is in the same one and still has to read it.
    $others = @(Get-ChildItem -LiteralPath $PtkRoot -Directory | Where-Object { $_.Name -ne $Plan.Name } | ForEach-Object { Get-InstalledPlan $_.Name })
    foreach ($folder in Get-ReadFolder $Plan) {
        if (-not ($others | Where-Object { $_.Account -eq $Plan.Account -and @(Get-ReadFolder $_) -contains $folder })) { $paths += $folder }
    }
    # Only an account of our own got this right from the installer.
    if ((Test-OwnAccount $Plan) -and $Plan.SecretFile) { $paths += $Plan.SecretFile }
    foreach ($path in $paths | Where-Object { Test-Path -LiteralPath $_ }) { Invoke-AccessTool @($path, '/remove:g', "*$sid", '/L') }
}

# ---- A local account for one program

# 48 characters that nobody sees. The first four are there because Windows can ask for a letter of each kind, a digit and a sign. The others are
# digits, because Windows refuses a password that contains the name of its account. "New-Object" in the place of "new", or a pipeline, would
# write it into the event log of a server that logs what modules do.
function New-RandomPassword {
    $bytes = New-Object byte[] 44
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    $text = 'a!Z!'
    foreach ($byte in $bytes) { $text += $byte % 10 }
    return [Net.NetworkCredential]::new('', $text).SecurePassword
}

# In no group, so it has the rights of an ordinary user and nothing else. The description, of up to 48 characters, says whose it is.
function New-ProgramAccount([string]$Name, [string]$Description) {
    # PowerShell 7 cannot run New-LocalUser itself, and hands it to Windows PowerShell.
    if ($PSVersionTable.PSVersion.Major -ge 6) { Import-Module Microsoft.PowerShell.LocalAccounts -UseWindowsPowerShell -Force -WarningAction SilentlyContinue }
    $null = New-LocalUser -Name $Name -Password (New-RandomPassword) -Description $Description -PasswordNeverExpires -AccountNeverExpires -UserMayNotChangePassword -ErrorAction Stop
}

# A task can only start with an account that has the right "Log on as a batch job".
function Set-BatchRight([string]$Sid, [bool]$Granted) {
    Import-AccountCode
    $number = [Security.Principal.SecurityIdentifier]$Sid
    $bytes = New-Object byte[] $number.BinaryLength
    $number.GetBinaryForm($bytes, 0)
    $code = [PtkAccounts]::SetRight($bytes, 'SeBatchLogonRight', $Granted)
    if ($code -and $Granted) { throw "Windows did not give the account the right `"Log on as a batch job`": $((New-Object ComponentModel.Win32Exception $code).Message)" }
}

# ---- The account that a service gets without ACCOUNT

# The right comes again at each installation, because somebody can have taken it away.
function Initialize-OwnAccount($Plan) {
    if (-not (Get-OwnUser $Plan)) {
        Write-Host "Creating the account $($Plan.Account), which runs nothing else"
        New-ProgramAccount $Plan.Account (Get-OwnMarker $Plan.Name)
    }
    Set-BatchRight (Get-PlanSid $Plan) $true
}

# $Next is the version that runs from now on, or nothing. The rights go first: icacls.exe does not know the number of an account that is gone.
# The program can have written something into the profile of its account, a folder below C:\Users. So that stays, unless Windows has created it
# after $Since, for an installation that failed. Returns it when it is still there.
function Remove-OwnAccount($Plan, $Next, [DateTime]$Since = [DateTime]::MaxValue) {
    if (-not (Test-OwnAccount $Plan)) { return }
    $sid = Get-PlanSid $Plan
    if (-not $sid -or ($Next -and (Get-PlanSid $Next) -eq $sid)) { return }
    Revoke-Access $Plan $Next
    Set-BatchRight $sid $false
    Remove-LocalUser -SID $sid
    $userProfile = Get-CimInstance Win32_UserProfile -Filter "SID='$sid'"
    if (-not $userProfile -or -not (Test-Path -LiteralPath $userProfile.LocalPath)) { return }
    $new = (Get-Item -LiteralPath $userProfile.LocalPath -Force).CreationTime -ge $Since
    # Windows can still hold the profile of a program that has just ended.
    for ($try = 0; $new -and $try -lt 20 -and (Test-Path -LiteralPath $userProfile.LocalPath); $try++) {
        if ($try) { Start-Sleep -Milliseconds 500 }
        $userProfile | Remove-CimInstance -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $userProfile.LocalPath) { return $userProfile.LocalPath }
}
