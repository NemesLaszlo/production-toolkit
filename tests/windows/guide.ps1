# Reads the commands of a guide out of the guide itself, so that a test runs what a reader copies.
# Returns each block with the heading above it, its number below this heading, and the line where it starts.
function Get-GuideBlock([string]$File, [string]$Language = 'powershell') {
    $heading = ''
    $open = ''
    $count = @{}
    $lines = [System.IO.File]::ReadAllLines($File)
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($open) {
            if ($lines[$i] -ne '```') { $text += $lines[$i]; continue }
            if ($open -eq $Language) {
                $count[$heading] = 1 + $count[$heading]
                [pscustomobject]@{ Name = "$heading, block $($count[$heading])"; Heading = $heading; Number = $count[$heading]; Text = $text -join "`n"; Line = $start }
            }
            $open = ''
        } elseif ($lines[$i] -match '^```(\w+)') {
            $open = $Matches[1]
            $text = @()
            $start = $i + 2
        } elseif ($lines[$i] -match '^#+ (.+)$') { $heading = $Matches[1] }
    }
}
