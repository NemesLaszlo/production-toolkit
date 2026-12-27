# Installs IIS with the example in reverse-proxy/iis, in front of a small application, and checks it from the outside with
# the same script as nginx and Apache. Changes the computer: run it on a machine for tests, such as a CI runner.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    . (Join-Path $PSScriptRoot 'helpers.ps1')
    $name = 'app.example.test'
    $work = Join-Path $env:TEMP 'ptk-iis'
    $null = New-Item -ItemType Directory $work -Force
    $python = (Get-Command python.exe).Source

    # PowerShell 7 hands this over to Windows PowerShell.
    powershell.exe -NoProfile -Command 'Install-WindowsFeature Web-Server, Web-WebSockets | Out-Null'
    $base = 'https://download.microsoft.com/download'
    foreach ($url in "$base/1/2/8/128E2E22-C1B9-44A4-BE2A-5859ED1D4592/rewrite_amd64_en-US.msi", "$base/E/9/8/E9849D6A-020E-47E4-9FD0-A023E99B54EB/requestRouter_amd64.msi") {
        $file = Join-Path $work (Split-Path $url -Leaf)
        Save-MicrosoftFile $url $file
        $installer = Start-Process msiexec.exe -ArgumentList "/i `"$file`" /quiet /norestart" -Wait -PassThru
        if ($installer.ExitCode -ne 0) { throw "$file could not be installed: $($installer.ExitCode)" }
    }

    New-ProxyCertificate $work $name 'test'
    $null = certutil.exe -f -p test -importpfx My "$work\app.pfx" NoRoot
    $script:thumbprint = (Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq "CN=$name").Thumbprint

    $script:backend = Start-Process $python -ArgumentList "`"$repo\tests\reverse-proxy\backend.py`"" -PassThru -WindowStyle Hidden
}

AfterAll { Stop-Process -Id $backend.Id -Force -ErrorAction SilentlyContinue }

Describe 'IIS as a reverse proxy' {
    It 'is set up, also a second time' {
        foreach ($i in 1, 2) { & "$repo\reverse-proxy\iis\setup.ps1" -ServerName $name -Upstream 127.0.0.1:8080 -Thumbprint $thumbprint }
        Test-Path "$env:SystemDrive\inetpub\proxy-$name\web.config" | Should -BeTrue
    }

    It 'passes the checks that nginx and Apache pass' { Assert-Proxy $name "$work\cert.pem" }

    It 'does not say which software it is' {
        $headers = (curl.exe --silent --include --insecure --resolve "${name}:443:127.0.0.1" "https://$name/") -join "`n"
        $headers | Should -Match ' 200 '
        $headers | Should -Not -Match 'X-Powered-By|Microsoft-IIS'
    }

    It 'can switch HSTS on and allow frames, and back' {
        $setup = @{ ServerName = $name; Upstream = '127.0.0.1:8080'; Thumbprint = $thumbprint }
        $ask = { param($path) (curl.exe --silent --include --insecure --retry 5 --retry-all-errors --resolve "${name}:443:127.0.0.1" "https://$name$path") -join "`n" }
        # Also when the whole server has the header already
        $appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
        & $appcmd set config -section:system.webServer/httpProtocol "/+customHeaders.[name='Strict-Transport-Security',value='max-age=60']" /commit:apphost
        $LASTEXITCODE | Should -Be 0
        try {
            & "$repo\reverse-proxy\iis\setup.ps1" @setup -Hsts -AllowFrames
            $headers = & $ask '/'
        } finally { & $appcmd set config -section:system.webServer/httpProtocol "/-customHeaders.[name='Strict-Transport-Security']" /commit:apphost }
        $LASTEXITCODE | Should -Be 0
        $headers | Should -Not -Match 'max-age=60'
        $headers | Should -Match ' 200 '
        $headers | Should -Match 'Strict-Transport-Security: max-age=31536000'
        $headers | Should -Not -Match 'X-Frame-Options'
        & $ask '/no-frames' | Should -Match 'X-Frame-Options: DENY'
        & "$repo\reverse-proxy\iis\setup.ps1" @setup
        $headers = & $ask '/'
        $headers | Should -Match 'X-Frame-Options: SAMEORIGIN'
        $headers | Should -Not -Match 'Strict-Transport-Security'
    }

    It 'refuses a certificate that is not there' {
        { & "$repo\reverse-proxy\iis\setup.ps1" -ServerName $name -Upstream 127.0.0.1:8080 -Thumbprint ('0' * 40) } | Should -Throw '*no certificate*'
    }
}
