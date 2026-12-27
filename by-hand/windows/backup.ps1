<#
.SYNOPSIS
Writes a folder into a dated .zip file in another place, and deletes the ones that are too old.

.DESCRIPTION
register-backup.ps1 lets it run every night. Copy it next to the folder. It needs no other file. A file that a program has open
cannot be copied, and the backup then fails. A database needs its own backup.
It also fails when there is a link to another folder in the data: the task may read everything, so a program that somebody has broken
into could get the files of others into the backup. Files that Windows deduplicates or keeps in a cloud are no links.

Exit codes: 0 = done, 1 = the backup failed, and the older ones are all still there, 2 = nothing was changed.

.PARAMETER Folder
The whole path of the folder with the data.

.PARAMETER Target
Where the files go, best a share of another server. A folder of its own for each application.

.PARAMETER Keep
How many files stay.

.EXAMPLE
& 'C:\Program Files\my-app\backup.ps1' 'C:\Program Files\my-app\data' '\\backup.example.com\my-app'
#>
[CmdletBinding()]
param([string]$Folder, [string]$Target, [int]$Keep = 14)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# What kind of reparse point it is, as the number that Windows keeps with it. PowerShell 5.1 only has a word for some of them.
function Get-ReparseTag([string]$Path) {
    if (-not ('Backup.Native' -as [type])) {
        Add-Type -Namespace Backup -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
private static extern IntPtr FindFirstFileW(string name, byte[] data);
[DllImport("kernel32.dll")]
private static extern bool FindClose(IntPtr handle);
public static uint GetTag(string path) {
    byte[] data = new byte[592]; // WIN32_FIND_DATAW, with the attributes at 0 and the tag at 36
    IntPtr handle = FindFirstFileW(path, data);
    if (handle == new IntPtr(-1)) throw new System.ComponentModel.Win32Exception();
    FindClose(handle);
    return (BitConverter.ToUInt32(data, 0) & 0x400) == 0 ? 0 : BitConverter.ToUInt32(data, 36);
}
'@
    }
    return '{0:X8}' -f [Backup.Native]::GetTag($Path)
}

# Windows also marks files like this that it deduplicates (80000013) or keeps in a cloud (9000.01A). They lead nowhere else. Every
# other kind counts as a link, also one that nobody here knows.
function Test-Link($Entry) {
    if (-not ($Entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
    return (Get-ReparseTag $Entry.FullName) -notmatch '\A(80000013|9000[0-9A-F]01A)\z'
}

# The first link in a folder, or nothing. It never looks behind one.
function Get-Link([string]$Path) {
    $folder = [System.IO.DirectoryInfo]$Path
    if (Test-Link $folder) { return $folder.FullName }
    foreach ($entry in $folder.GetFileSystemInfos()) {
        if (Test-Link $entry) { return $entry.FullName }
        if ($entry -is [System.IO.DirectoryInfo]) {
            $link = Get-Link $entry.FullName
            if ($link) { return $link }
        }
    }
}

function Assert-NoLink([string]$Path) {
    # With this in front, long paths work too.
    $link = Get-Link "$(if ($Path -match '\A[A-Za-z]:') { '\\?\' })$Path"
    if ($link) { throw "$($link -replace '\A\\\\\?\\') is a link, and the files behind it do not belong into this backup. If nobody here created it, the program did: find out why." }
}

$code = 2
$new = ''
try {
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { throw "There is no folder '$Folder'." }
    if (-not $Target -or -not (Test-Path -LiteralPath $Target -PathType Container)) {
        throw "'$Target' is not there, or $([Security.Principal.WindowsIdentity]::GetCurrent().Name) on $env:COMPUTERNAME may not read it."
    }
    if ($Keep -lt 1) { throw 'At least one file has to stay.' }
    $Folder = $Folder.TrimEnd('\')
    $Target = $Target.TrimEnd('\')

    $code = 1
    # tar.exe follows links.
    Assert-NoLink $Folder
    # Under another name first, so that a run that was cut off never looks like a backup.
    $new = "$Target\new.zip"
    # Not the first tar.exe in PATH: the one of Git writes no .zip.
    & "$env:SystemRoot\System32\tar.exe" -a -c -f $new -C (Split-Path $Folder -Parent) (Split-Path $Folder -Leaf)
    if ($LASTEXITCODE -ne 0) { throw "tar.exe ended with $LASTEXITCODE" }
    # Once more, because the program goes on while tar.exe reads.
    Assert-NoLink $Folder
    $file = "$Target\$(Get-Date -Format yyyy-MM-dd-HHmmss).zip"
    Move-Item -LiteralPath $new $file
    # Only now, so that there is always one that is complete. And only files with a name from above.
    Get-ChildItem -LiteralPath $Target -Filter *.zip | Where-Object { $_.Name -match '\A\d{4}-\d\d-\d\d-\d{6}\.zip\z' } |
        Sort-Object Name -Descending | Select-Object -Skip $Keep | Remove-Item
    $code = 0
    Write-Host "$file, $([Math]::Ceiling((Get-Item -LiteralPath $file).Length / 1KB)) KB"
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    if ($new) { Remove-Item -LiteralPath $new -ErrorAction SilentlyContinue }
}
exit $code
