# Installs IIS with the example in reverse-proxy/iis, in front of a small application, and checks it from the outside with
# the same script as nginx and Apache. Changes the computer: run it on a machine for tests, such as a CI runner.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $name = 'app.example.test'
    $work = Join-Path $env:TEMP 'sdt-iis'
    $null = New-Item -ItemType Directory $work -Force
    $python = (Get-Command python.exe).Source

    # PowerShell 7 hands this over to Windows PowerShell.
    powershell.exe -NoProfile -Command 'Install-WindowsFeature Web-Server, Web-WebSockets | Out-Null'
    $base = 'https://download.microsoft.com/download'
    foreach ($url in "$base/1/2/8/128E2E22-C1B9-44A4-BE2A-5859ED1D4592/rewrite_amd64_en-US.msi", "$base/E/9/8/E9849D6A-020E-47E4-9FD0-A023E99B54EB/requestRouter_amd64.msi") {
        $file = Join-Path $work (Split-Path $url -Leaf)
        curl.exe --fail --silent --show-error --retry 3 --output $file $url
        $signature = Get-AuthenticodeSignature $file
        if ("$($signature.Status)" -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike '*O=Microsoft Corporation*') { throw "$file is not signed by Microsoft" }
        $installer = Start-Process msiexec.exe -ArgumentList "/i `"$file`" /quiet /norestart" -Wait -PassThru
        if ($installer.ExitCode -ne 0) { throw "$file could not be installed: $($installer.ExitCode)" }
    }

    # The same kind of certificate as in tests/reverse-proxy.sh
    $openssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    [System.IO.File]::WriteAllText("$work\openssl.cnf", "[req]`ndistinguished_name=n`nx509_extensions=e`nprompt=no`n[n]`nCN=$name`n[e]`nsubjectAltName=DNS:$name`nbasicConstraints=critical,CA:TRUE`nsubjectKeyIdentifier=hash`n")
    cmd.exe /c "`"$openssl`" req -x509 -newkey rsa:2048 -nodes -days 2 -config `"$work\openssl.cnf`" -keyout `"$work\key.pem`" -out `"$work\cert.pem`" 2>nul"
    & $openssl pkcs12 -export -inkey "$work\key.pem" -in "$work\cert.pem" -out "$work\cert.pfx" -passout pass:test
    $null = certutil.exe -f -p test -importpfx My "$work\cert.pfx" NoRoot
    $script:thumbprint = (Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq "CN=$name").Thumbprint

    $script:backend = Start-Process $python -ArgumentList "`"$repo\tests\reverse-proxy\backend.py`"" -PassThru -WindowStyle Hidden
}

AfterAll { Stop-Process -Id $backend.Id -Force -ErrorAction SilentlyContinue }

Describe 'IIS as a reverse proxy' {
    It 'is set up, also a second time' {
        foreach ($i in 1, 2) { & "$repo\reverse-proxy\iis\setup.ps1" -ServerName $name -Upstream 127.0.0.1:8080 -Thumbprint $thumbprint }
        Test-Path "$env:SystemDrive\inetpub\proxy-$name\web.config" | Should -BeTrue
    }

    It 'passes the checks that nginx and Apache pass' {
        # Its own address and not 127.0.0.1, so that the address of the client is known
        $address = & $python -c 'import socket; print(socket.gethostbyname(socket.gethostname()))'
        $output = & $python "$repo\tests\reverse-proxy\check.py" $address $name "$work\cert.pem"
        $code = $LASTEXITCODE
        $output | ForEach-Object { Write-Host "  $_" }
        $code | Should -Be 0 -Because ($output -join "`n")
    }

    It 'does not say which software it is' {
        $headers = (curl.exe --silent --include --insecure --resolve "${name}:443:127.0.0.1" "https://$name/") -join "`n"
        $headers | Should -Match ' 200 '
        $headers | Should -Not -Match 'X-Powered-By|Microsoft-IIS'
    }

    It 'refuses a certificate that is not there' {
        { & "$repo\reverse-proxy\iis\setup.ps1" -ServerName $name -Upstream 127.0.0.1:8080 -Thumbprint ('0' * 40) } | Should -Throw '*no certificate*'
    }
}
