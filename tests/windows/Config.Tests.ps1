# How service.conf is read, what the plan looks like, what new.ps1 writes and what an update changes in the files. Needs no
# administrator rights and no Docker.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    . (Join-Path $repo 'windows\config.ps1')
    . (Join-Path $repo 'windows\checks.ps1')
    . (Join-Path $PSScriptRoot 'helpers.ps1')
    $work = Join-Path $TestDrive 'my app'
    $null = New-Item -ItemType Directory $work
    Copy-Item "$env:SystemRoot\System32\where.exe" "$work\app.exe"
    Set-Content "$work\compose.yaml" 'services: {}'

    function Get-Plan([string[]]$Lines) {
        [System.IO.File]::WriteAllLines("$work\service.conf", $Lines)
        return New-ServicePlan (Read-ServiceConfig "$work\service.conf")
    }
    function Get-ProgramPlan([string[]]$Lines) { return Get-Plan (@('NAME=app', 'TYPE=program', 'COMMAND=./app.exe') + $Lines) }
    function Get-DockerPlan([string[]]$Lines) { return Get-Plan (@('NAME=app', 'TYPE=docker', 'IMAGE=nginx:1') + $Lines) }
    function Get-SitePlan([string[]]$Lines) { return Get-Plan (@('NAME=app', 'TYPE=iis', 'SITE_FOLDER=./releases/1.0.0', 'HOST_NAME=App.example.com') + $Lines) }
    function Invoke-Toolkit([string[]]$Arguments, [int]$Code = 0) { return Invoke-Checked "$repo\toolkit.ps1" $Arguments $Code }
    function Invoke-New([string[]]$Arguments, [int]$Code = 0) { return Invoke-Checked "$repo\windows\new.ps1" $Arguments $Code }
}

Describe 'service.conf' {
    It 'gives a program an account with few rights' {
        $plan = Get-ProgramPlan 'ARGUMENT=--port', 'ARGUMENT=5000'
        $plan.Program | Should -Be "$work\app.exe"
        $plan.Arguments | Should -Be '--port', '5000'
        $plan.Account, $plan.OwnAccount | Should -Be 'app', $true
        (Get-ProgramPlan 'NATIVE_SERVICE=yes') | ForEach-Object { $_.Account, $_.OwnAccount } | Should -Be 'NT SERVICE\app', $false
        (Get-ProgramPlan 'ACCOUNT=LOCAL SERVICE') | ForEach-Object { $_.Account, $_.OwnAccount } | Should -Be 'LOCAL SERVICE', $false
    }

    It 'gives two services with long names two accounts, with names that Windows takes' {
        Get-OwnAccountName 'a-name-of-twenty-cha' | Should -Be 'a-name-of-twenty-cha'
        $names = 'customer-portal-backup-files', 'customer-portal-backup-database' | ForEach-Object { Get-OwnAccountName $_ }
        $names[0] | Should -Be (Get-OwnAccountName 'customer-portal-backup-files')
        $names[0] | Should -Not -Be $names[1]
        foreach ($name in $names) { $name | Should -Match '\Acustomer-po-[0-9a-f]{8}\z' }
        # The longest name that is allowed. Windows takes 48 characters.
        (Get-OwnMarker ('a' * 31)).Length | Should -BeLessOrEqual 48
    }

    It 'does not print what is in a Compose file' {
        $null = New-Item -ItemType Directory "$work\print" -Force
        Set-Content "$work\print\compose.yaml" 'services: {} # secret-in-compose'
        Set-Content "$work\print\service.conf" 'NAME=app', 'TYPE=compose'
        $output = Invoke-Checked "$repo\windows\install.ps1" '-Config', "$work\print\service.conf", '-Print'
        $output | Should -BeLike '*not shown*'
        $output | Should -Not -BeLike '*secret-in-compose*'
    }

    It 'prefers WINDOWS_ keys and ignores LINUX_ keys' {
        $plan = Get-Plan 'NAME=app', 'TYPE=program', 'WINDOWS_COMMAND=./app.exe', 'COMMAND=python3', 'LINUX_ARGUMENT=linux', 'WINDOWS_ARGUMENT=windows', 'ARGUMENT=both'
        $plan.Program | Should -Be "$work\app.exe"
        $plan.Arguments | Should -Be 'windows'
    }

    It 'keeps values unchanged' {
        $plan = Get-ProgramPlan 'ARGUMENT=a "b" $HOME 100% \', 'ARGUMENT=x=y=', "ENV=NAME=J$([char]0xF3)zsef = 1"
        $plan.Arguments[0] | Should -Be 'a "b" $HOME 100% \'
        $plan.Arguments[1] | Should -Be 'x=y='
        $plan.Environment[0] | Should -Be "NAME=J$([char]0xF3)zsef = 1"
    }

    It 'refuses <Line>' -ForEach @(
        @{ Line = 'COMAND=x'; Message = '*line 4: unknown key COMAND*' }
        @{ Line = 'LINUX_PROT=x'; Message = '*unknown key LINUX_PROT*' }
        @{ Line = 'NAME=other'; Message = '*NAME is set twice*' }
        @{ Line = 'just text'; Message = '*line 4: expected KEY=value*' }
        @{ Line = 'HARDENING=maybe'; Message = '*must be yes or no*' }
        @{ Line = 'STOP_TIMEOUT=30s'; Message = '*must be a whole number*' }
        @{ Line = 'NO_RESTART_EXIT_CODE=0'; Message = '*between 1 and 255*' }
        @{ Line = 'NO_RESTART_EXIT_CODE=256'; Message = '*between 1 and 255*' }
        @{ Line = 'IMAGE=nginx'; Message = '*IMAGE cannot be used with TYPE=program*' }
        @{ Line = 'JOB_TIMEOUT=5'; Message = '*needs SCHEDULE*' }
        @{ Line = 'WRITABLE_PATH=.'; Message = '*contains the program or service.conf*' }
        @{ Line = 'SCHEDULE=*/5 * * * *'; Message = '*is not understood*' }
        @{ Line = 'SCHEDULE=daily 24:00'; Message = '*is not understood*' }
        @{ Line = 'SCHEDULE=every 100h'; Message = '*is not understood*' }
        @{ Line = 'SITE_FOLDER=.'; Message = 'SITE_FOLDER cannot be used with TYPE=program*' }
        @{ Line = 'HOST_NAME=x'; Message = 'HOST_NAME cannot be used with TYPE=program*' }
        @{ Line = 'CERTIFICATE=x'; Message = 'CERTIFICATE cannot be used with TYPE=program*' }
        @{ Line = 'WORKING_FOLDER=./missing'; Message = 'WORKING_FOLDER *missing does not exist.' }
    ) {
        { Get-ProgramPlan $Line } | Should -Throw $Message
    }

    It 'starts a program in WORKING_FOLDER, or next to service.conf without it' {
        $null = New-Item -ItemType Directory "$work\releases\1.0.0\data" -Force
        (Get-ProgramPlan @()).WorkingFolder | Should -Be $work
        (Get-ProgramPlan 'WORKING_FOLDER=./releases/1.0.0').WorkingFolder | Should -Be "$work\releases\1.0.0"
        { Get-ProgramPlan 'WORKING_FOLDER=./releases/1.0.0', 'WRITABLE_PATH=./releases' } | Should -Throw '*contains the program or service.conf*'
        (Get-ProgramPlan 'WORKING_FOLDER=./releases/1.0.0', 'WRITABLE_PATH=./releases/1.0.0/data').WritablePaths | Should -Be "$work\releases\1.0.0\data"
        { Get-ProgramPlan 'WORKING_FOLDER=./releases/1.0.0', 'NATIVE_SERVICE=yes' } | Should -Throw 'WORKING_FOLDER cannot be used with NATIVE_SERVICE=yes*'
        { Get-DockerPlan 'WORKING_FOLDER=.' } | Should -Throw 'WORKING_FOLDER cannot be used with TYPE=docker*'
    }

    It 'says what runs, without arguments that can be secrets' {
        $null = New-Item -ItemType Directory "$work\releases\1.0.0" -Force
        (Get-ProgramPlan 'ARGUMENT=--password=x').Runs | Should -Be './app.exe'
        (Get-ProgramPlan 'ARGUMENT=--password=x', 'ARGUMENT=releases/1.0.0/app.dll').Runs | Should -Be 'releases/1.0.0/app.dll'
        (Get-ProgramPlan 'WORKING_FOLDER=./releases/1.0.0', 'ARGUMENT=releases/1.0.0/app.dll').Runs | Should -Be './releases/1.0.0'
        (Get-DockerPlan @()).Runs | Should -Be 'nginx:1'
        Set-Content "$work\two.yaml" 'services:', '  a:', '    image: "me/b:2" # new', '  b: { }', '    image: me/a:1', '#   image: me/c:1', '    image: me/a:1'
        (Get-Plan 'NAME=app', 'TYPE=compose', 'COMPOSE_FILE=two.yaml').Runs | Should -Be 'me/a:1, me/b:2'
    }

    It 'refuses the name "<_>"' -ForEach '', 'App', 'my_app', '..\x', 'a b', '1app' {
        { Get-Plan "NAME=$_", 'TYPE=program', 'COMMAND=./app.exe' } | Should -Throw 'NAME must be*'
    }

    It 'does not show the value of a variable in an error' {
        { Get-ProgramPlan 'ENV=my password=secret123' } | Should -Throw 'Every ENV line must look like ENV=NAME=value.'
    }

    It 'refuses secrets for a native service, because the registry is no place for them' {
        Set-Content "$work\secrets.env" 'A=b'
        { Get-ProgramPlan 'NATIVE_SERVICE=yes', 'ENV_FILE=./secrets.env' } | Should -Throw '*cannot be used with NATIVE_SERVICE=yes*'
    }

    It 'refuses a script as the program and says what to do' {
        Set-Content "$work\app.cmd" 'echo'
        { Get-Plan 'NAME=app', 'TYPE=program', 'COMMAND=./app.cmd' } | Should -Throw '*is not an .exe file*'
    }

    It 'reads every example' {
        Copy-Item "$repo\examples" "$work\examples" -Recurse
        foreach ($folder in Get-ChildItem "$work\examples" -Directory) {
            # The files with secrets are not in Git, only an example for each of them
            Get-ChildItem $folder.FullName -Recurse -Filter *.env.example | ForEach-Object { Copy-Item $_.FullName ($_.FullName -replace '\.example$') }
            # Python is not on every computer
            if ($folder.Name -eq 'program' -and -not (Find-Program 'python.exe')) { continue }
            (New-ServicePlan (Read-ServiceConfig "$($folder.FullName)\service.conf")).Name | Should -BeLike 'example-*'
        }
    }
}

Describe 'Docker' {
    It 'builds the arguments' {
        $plan = Get-DockerPlan 'PORT=127.0.0.1:8080:80', 'VOLUME=data:/data', 'VOLUME=./app.exe:/app:ro', 'DOCKER_OPTION=--memory=1g', 'DOCKER_OPTION=-eMODE=d', 'ARGUMENT=serve'
        $plan.Arguments -join ' ' | Should -BeLike "run --name app --label *=app --stop-timeout 30 --log-driver local --security-opt no-new-privileges --publish 127.0.0.1:8080:80 --volume data:/data --volume $work\app.exe:/app:ro --memory=1g -eMODE=d nginx:1 serve"
        $plan.Account | Should -Be 'SYSTEM'
    }

    It 'understands volumes of Windows containers' {
        (Get-DockerPlan "VOLUME=${work}:C:\data", 'VOLUME=data:C:\other').Arguments | Should -Contain "${work}:C:\data"
    }

    It 'refuses <Line>' -ForEach @(
        @{ Line = 'VOLUME=./missing.json:/app/settings.json'; Message = '*missing.json does not exist*' }
        @{ Line = 'VOLUME=site/html:/html'; Message = '*A path starts with*' }
        @{ Line = 'PORT=80'; Message = "PORT '80'*" }
        @{ Line = 'DOCKER_OPTION=--restart=always'; Message = '*the toolkit manages it*' }
        @{ Line = 'DOCKER_OPTION=-itd'; Message = '*the toolkit manages it*' }
        @{ Line = 'DOCKER_OPTION=-lproduction-toolkit.service=other'; Message = '*the toolkit manages it*' }
        @{ Line = 'DOCKER_OPTION=--label-file=x'; Message = '*the toolkit manages it*' }
        @{ Line = 'ACCOUNT=SYSTEM'; Message = 'ACCOUNT cannot be used with TYPE=docker*' }
        @{ Line = 'DESCRIPTION=C:\data\'; Message = '*must not end with a backslash*' }
        @{ Line = 'DOCKER_OPTION=memory=1g'; Message = '*must start with a hyphen*' }
    ) {
        { Get-DockerPlan $Line } | Should -Throw $Message
    }
}

Describe 'IIS' {
    BeforeAll {
        $site = "$work\releases\1.0.0"
        $null = New-Item -ItemType Directory $site -Force
        $script:thumbprint = 'ab' * 20
    }
    BeforeEach { Set-Content "$site\web.config" '<configuration><location path="."><system.webServer><aspNetCore processPath="dotnet" /></system.webServer></location></configuration>' }

    It 'gives a site an account of its own' {
        $plan = Get-SitePlan "CERTIFICATE=$thumbprint", 'ENV=A=b', 'WRITABLE_PATH=./data', 'HEALTH_URL=https://app.example.com/health', 'STOP_TIMEOUT=45'
        $plan.Account | Should -Be 'IIS AppPool\app'
        $plan.SiteFolder | Should -Be $site
        $plan.HostName | Should -BeExactly 'app.example.com'
        $plan.Certificate | Should -BeExactly $thumbprint.ToUpperInvariant()
        $plan.WritablePaths | Should -Be "$work\data"
        $plan.AspNetCore | Should -BeTrue
        $plan.ErrorPages | Should -BeFalse
        $plan.Runs | Should -Be './releases/1.0.0'
        $plan.ReadFiles | Should -Contain "$site\web.config"
        (Get-SitePlan 'ACCOUNT=DOMAIN\app$').Account | Should -Be 'DOMAIN\app$'
    }

    It 'knows the number of that account before IIS has created it' {
        # From the documentation of Windows
        Get-AccountSid 'IIS AppPool\DefaultAppPool' | Should -Be 'S-1-5-82-3006700770-424185619-1745488364-794895919-4004696415'
    }

    It 'keeps secrets out of what -Print shows' {
        Set-Content "$work\site.env" 'PASSWORD=secret-in-file'
        $null = Get-SitePlan 'ENV_FILE=./site.env'
        Invoke-Checked "$repo\windows\install.ps1" '-Config', "$work\service.conf", '-Print' | Should -Not -BeLike '*secret-in-file*'
    }

    It 'refuses <Line>' -ForEach @(
        @{ Line = 'COMMAND=x'; Message = 'COMMAND cannot be used with TYPE=iis*' }
        @{ Line = 'WORKING_FOLDER=.'; Message = 'WORKING_FOLDER cannot be used with TYPE=iis*' }
        @{ Line = 'SCHEDULE=daily 03:00'; Message = 'SCHEDULE cannot be used with TYPE=iis*' }
        @{ Line = 'NO_RESTART_EXIT_CODE=3'; Message = 'NO_RESTART_EXIT_CODE cannot be used with TYPE=iis*' }
        @{ Line = 'ACCOUNT=LOCAL SERVICE'; Message = '*managed service account*' }
        @{ Line = 'CERTIFICATE=ab cd'; Message = '*40 characters*' }
        @{ Line = 'WRITABLE_PATH=./releases'; Message = '*contains the site or service.conf*' }
        @{ Line = 'WRITABLE_PATH=./releases/1.0.0/uploads'; Message = '*is in SITE_FOLDER*' }
        @{ Line = 'HEALTH_URL=http://127.0.0.1/'; Message = '*has to start with http://app.example.com/*' }
        @{ Line = 'HEALTH_URL=https://app.example.com/'; Message = '*has to start with http://app.example.com/*' }
        @{ Line = 'HEALTH_URL=http://app.example.com.evil/'; Message = '*has to start with*' }
        @{ Line = 'STOP_TIMEOUT=0'; Message = '*at least 1*' }
    ) {
        { Get-SitePlan $Line } | Should -Throw $Message
    }

    It 'refuses a site that would send service.conf to everybody' {
        { Get-Plan 'NAME=app', 'TYPE=iis', 'SITE_FOLDER=.', 'HOST_NAME=a.example.com' } | Should -Throw '*the whole world could read it*'
    }

    It 'refuses a .NET application without web.config, and one that IIS cannot read' {
        Set-Content "$site\web.config" '<configuration>'
        { Get-SitePlan @() } | Should -Throw 'IIS cannot read*web.config*'
        Remove-Item "$site\web.config"
        (Get-SitePlan @()).AspNetCore | Should -BeFalse
        Set-Content "$site\app.runtimeconfig.json" '{}'
        try { { Get-SitePlan @() } | Should -Throw '*without its web.config*' } finally { Remove-Item "$site\app.runtimeconfig.json" }
    }
}

Describe 'Another version' {
    It 'accepts <_>' -ForEach '1.4.0', 'v1.4.0', '1355', '1.0', '2026.12.1-rc.1', 'sha-3f2a1b', ('1' * 128) { Test-Version $_ | Should -BeTrue }

    It 'refuses "<_>"' -ForEach '', 'latest', 'whoami', '1.4.0; calc', '1.4.0 ', "1.4.0`n", '-1', '.1', '../1', '1/2', '1@sha256', '$1', ('1' * 129) { Test-Version $_ | Should -BeFalse }

    It 'changes <Text>' -ForEach @(
        @{ Before = 'releases/'; Text = 'COMMAND=./releases/1.0.0/app.exe'; Expected = 'COMMAND=./releases/2.0/app.exe' }
        @{ Before = 'releases/'; Text = 'COMMAND=.\releases\v1.0.0-rc.1\app.exe'; Expected = 'COMMAND=.\releases\2.0\app.exe' }
        @{ Before = 'releases/'; Text = "ARGUMENT=releases/1`r`n# ARGUMENT=releases/1`rWINDOWS_COMMAND=releases/1 releases/1`n"; Expected = "ARGUMENT=releases/2.0`r`n# ARGUMENT=releases/1`rWINDOWS_COMMAND=releases/2.0 releases/2.0`n" }
        @{ Before = 'releases/'; Text = "ENV=NOTES=https://example.com/releases/latest`nLINUX_SITE_FOLDER=releases/1"; Expected = "ENV=NOTES=https://example.com/releases/latest`nLINUX_SITE_FOLDER=releases/2.0" }
        @{ Before = 'releases/'; Text = "ENV_FILE=./releases/1/app.env`nWINDOWS_ENV_FILE=releases\1\app.env"; Expected = "ENV_FILE=./releases/2.0/app.env`nWINDOWS_ENV_FILE=releases\2.0\app.env" }
        @{ Before = 'nginx:'; Text = "$([char]0xFEFF)IMAGE=nginx:1.0"; Expected = "$([char]0xFEFF)IMAGE=nginx:2.0" }
        @{ Before = 'nginx:'; Text = "$([char]0xEF)$([char]0xBB)$([char]0xBF)IMAGE=nginx:1.0"; Expected = "$([char]0xEF)$([char]0xBB)$([char]0xBF)IMAGE=nginx:2.0" }
        @{ Before = 'nginx:'; Text = "IMAGE=nginx:1.0`n  image: me/nginx:latest"; Expected = "IMAGE=nginx:2.0`n  image: me/nginx:latest" }
        @{ Before = 'nginx:'; Text = "services:`n  nginx:`n    image: nginx:1`n    volumes: [nginx:/data]"; Expected = "services:`n  nginx:`n    image: nginx:2.0`n    volumes: [nginx:/data]" }
        @{ Before = 'r:5000/a.b:'; Text = '- "image": "r:5000/a.b:1"'; Expected = '- "image": "r:5000/a.b:2.0"' }
    ) {
        (Get-VersionedText @{ f = $Text } $Before '2.0').f | Should -BeExactly $Expected
    }

    It 'looks at every line for a text that somebody has given' {
        (Get-VersionedText @{ f = "TAG=v1`n# TAG=v1" } 'TAG=v' '2.0' -AnyLine).f | Should -BeExactly "TAG=v2.0`n# TAG=v1"
        (Get-VersionedText @{ f = 'ENV=X=releases/1' } 'releases/' '2.0' -AnyLine).f | Should -BeExactly 'ENV=X=releases/2.0'
        # It counts as it is, also in the middle of a word.
        (Get-VersionedText @{ f = 'IMAGE=ghcr.io/me/my-app:1.0.0' } 'my-app:' '2.0' -AnyLine).f | Should -BeExactly 'IMAGE=ghcr.io/me/my-app:2.0'
        { Get-VersionedText @{ f = 'IMAGE=ghcr.io/me/my-app:1.0.0' } 'my-app:' '2.0' } | Should -Throw "'my-app:' is not in*"
    }

    It 'names the lines that keep the version from before' {
        $script:notes = @()
        Mock Write-Host { $script:notes += "$Object" }
        $text = "COMMAND=./releases/1.0.0/app.exe`nENV=LIBRARY=./releases/1.0.0/lib`n# ENV=releases/1.0.0`nENV=OLD=releases/0.9`nENV=LONG=releases/1.0.0-rc`nARGUMENT=releases\1.1\x`nENV=A=.\releases\1.1\a;releases/1.1"
        (Get-VersionedText @{ 'a.conf' = $text } 'releases/' '2.0')['a.conf'] | Should -BeExactly $text.Replace('COMMAND=./releases/1.0.0', 'COMMAND=./releases/2.0').Replace('ARGUMENT=releases\1.1', 'ARGUMENT=releases\2.0')
        $notes | Should -Be 'NOTE: these lines name the version from before as well, and stay as they are:', '  a.conf, line 2: releases/1.0.0', '  a.conf, line 7: releases/1.1'
        $script:notes = @()
        $null = Get-VersionedText @{ f = "IMAGE=app:1`nENV=NEXT=app:2" } 'app:' '3'
        $notes | Should -BeNullOrEmpty
    }

    It 'refuses a file in the place of a folder for each version: <_>' -ForEach 'releases/app-1.0.0.jar', '.\releases\1.0.0.ZIP', 'releases/1.0.0.tar.gz --quiet' {
        { Get-VersionedText @{ f = "#`nARGUMENT=$_" } 'releases/' '2.0' } | Should -Throw '*has to be a version*f, line 2'
        { Get-VersionedText @{ f = "#`nARGUMENT=$_" } 'releases/' '2.0' -AnyLine } | Should -Throw '*has to be a version*f, line 2'
    }

    It 'names the file and the line of what is no version' {
        { Get-VersionedText @{ 'a.conf' = "#`nIMAGE=app:1"; 'b.yaml' = "x:`r`n  y:`r`n    image: app:latest`r`n    image: app:1@sha256:0" } 'app:' '2.0' } |
            Should -Throw "*Correct:*b.yaml, line 3*b.yaml, line 4"
    }

    It 'refuses <Text>' -ForEach @(
        @{ Text = 'image: app:1.0.0@sha256:00'; Message = '*has to be a version*' }
        @{ Text = 'image: app:${TAG}'; Message = '*has to be a version*' }
        @{ Text = 'image: app:latest'; Message = '*has to be a version*' }
        @{ Text = "image: app:1.0`nimage: app:1.0+x"; Message = '*has to be a version*' }
        @{ Text = "# image: app:1.0`nimage: me/app:1.0"; Message = "'app:' is not in*" }
    ) {
        { Get-VersionedText @{ f = $Text } 'app:' '2.0' } | Should -Throw $Message
    }

    It 'finds out what stands in front of the version' {
        $config = { param($Lines) [System.IO.File]::WriteAllLines("$work\service.conf", [string[]]$Lines); Read-ServiceConfig "$work\service.conf" }
        Get-VersionPrefix (& $config 'TYPE=docker', 'IMAGE=r.example.com:5000/me/app:1.0') '' | Should -Be 'r.example.com:5000/me/app:'
        Get-VersionPrefix (& $config 'TYPE=docker', 'IMAGE=app:1.0@sha256:00') '' | Should -Be 'app:'
        Get-VersionPrefix (& $config 'TYPE=program', 'COMMAND=x') '' | Should -Be 'releases/'
        Get-VersionPrefix (& $config 'TYPE=iis') '' | Should -Be 'releases/'
        Set-Content "$work\one.yaml" '    image: me/app:1', '    image: me/app:1'
        Get-VersionPrefix (& $config 'TYPE=compose') "$work\one.yaml" | Should -Be 'me/app:'
        Add-Content "$work\one.yaml" '    image: postgres:18'
        { Get-VersionPrefix (& $config 'TYPE=compose') "$work\one.yaml" } | Should -Throw '*names several images*-Image me/app*-Image postgres*'
    }

    It 'brings back every byte of <Name>' -ForEach @(
        @{ Name = 'UTF-8 with a byte order mark'; Bytes = [byte[]](0xEF, 0xBB, 0xBF, 0x23, 0xC3, 0xA1, 13, 10) }
        @{ Name = 'ANSI'; Bytes = [byte[]](0x23, 0xE1, 0x81, 0xFF, 10) }
        @{ Name = 'UTF-16'; Bytes = [byte[]](0xFF, 0xFE, 0x23, 0, 0xE1, 0, 13, 0, 10, 0) }
    ) {
        $encoding = Get-FileEncoding $Bytes
        $text = $encoding.GetString($Bytes)
        $encoding.GetBytes($text) | Should -Be $Bytes
        # The first line is a comment, also behind the byte order mark.
        $changed = (Get-VersionedText @{ f = "$($text.TrimEnd())releases/1`nCOMMAND=releases/1" } 'releases/' '2').f
        $changed | Should -BeLike "*releases/1`nCOMMAND=releases/2"
        (Get-VersionedText @{ f = "$($text.TrimEnd())releases/1`nCOMMAND=releases/1" } 'releases/' '2' -AnyLine).f | Should -BeLike "*releases/1`nCOMMAND=releases/2"
    }
}

Describe 'new.ps1' {
    BeforeEach { $script:folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) }

    It 'writes a service.conf that the installer accepts, for <Type>' -ForEach @(
        @{ Type = 'docker'; Options = '-Image', 'r:5000/me/my-app:1.2.3', '-Port', '8081:80', '-Data', '/data', '-Health', '/health'; Health = 'http://127.0.0.1:8081/health' }
        @{ Type = 'program'; Options = '-Program', 'releases\1.0.0\my-app.exe', '-Port', '8081', '-Data', '/data'; Health = 'http://127.0.0.1:8081/' }
        @{ Type = 'compose'; Options = @('-Compose'); Health = 'http://127.0.0.1:8080/' }
        @{ Type = 'iis'; Options = '-Site', 'releases\1.0.0\', '-HostName', 'app.example.com', '-Certificate', ('0a' * 20), '-Data', 'data'; Health = 'https://app.example.com/' }
    ) {
        Invoke-Toolkit (@('new', 'my-app', '-Folder', $folder) + $Options) | Should -BeLike "*Created $folder\service.conf*install*"
        $null = New-Item -ItemType Directory "$folder\releases\1.0.0" -Force
        Copy-Item "$work\app.exe" "$folder\releases\1.0.0\my-app.exe"
        Set-Content "$folder\compose.yaml" 'services: {}'
        $plan = New-ServicePlan (Read-ServiceConfig "$folder\service.conf")
        $plan.Type | Should -Be $Type
        $plan.HealthUrl | Should -Be $Health
        $plan.SecretFile | Should -Be "$folder\my-app.env"
        if ($Type -eq 'docker') { $plan.Arguments -join ' ' | Should -BeLike '*8081:80 --volume my-app-data:/data*--env DATA_FOLDER=/data*--memory=1g*' }
        if ('program', 'iis' -contains $Type) {
            $plan.WritablePaths | Should -Be "$folder\data"
            $plan.Environment | Should -Contain "DATA_FOLDER=$folder\data"
        }
        if ($Type -eq 'program') {
            $plan.WorkingFolder | Should -Be "$folder\releases\1.0.0"
            $plan.Environment | Should -Be 'PORT=8081', "DATA_FOLDER=$folder\data"
        }
        # Nobody but administrators and Windows. The installer adds the account of a program.
        $readers = (Get-Rule "$folder\my-app.env").IdentityReference.Value | Sort-Object
        # Without administrator rights, also the user, who could not fill in the file otherwise.
        $expected = @('S-1-5-18', 'S-1-5-32-544') + @(if (-not (Test-Administrator)) { Get-MySid })
        $readers | Should -Be ($expected | Sort-Object)
        Read-File "$folder\service.conf" | Should -Not -Match '[^\x20-\x7e\n]'
    }

    It 'closes the file with the passwords also in a folder that does not pass on its rights' {
        $me = Get-MySid
        $null = New-Item -ItemType Directory $folder
        (Invoke-Tool "$env:SystemRoot\System32\icacls.exe" @($folder, '/inheritance:r', '/grant:r', "*${me}:F")).Code | Should -Be 0
        $null = Invoke-Toolkit 'new', 'my-app', '-Folder', $folder, '-Image', 'r:5000/me/my-app:1.2.3'
        $readers = (Get-Rule "$folder\my-app.env").IdentityReference.Value | Sort-Object
        $readers | Should -Be (@('S-1-5-18', 'S-1-5-32-544') + @(if (-not (Test-Administrator)) { $me }) | Sort-Object)
    }

    It 'knows what runs <File>' -ForEach @(
        @{ File = 'app.dll'; Lines = 'COMMAND=dotnet.exe', 'ARGUMENT=app.dll', 'ENV=ASPNETCORE_URLS=http://127.0.0.1:8080' }
        @{ File = 'app.jar'; Lines = 'COMMAND=java.exe', 'ARGUMENT=-jar', 'ARGUMENT=app.jar', 'ENV=SERVER_PORT=8080', 'ENV=SERVER_ADDRESS=127.0.0.1' }
        @{ File = 'server.js'; Lines = 'COMMAND=node.exe', 'ARGUMENT=server.js', 'ENV=PORT=8080' }
        @{ File = 'app.py'; Lines = 'COMMAND=python.exe', 'ARGUMENT=app.py', 'ENV=PORT=8080' }
    ) {
        $null = Invoke-New 'my-app', '-Program', "releases\1.0.0\$File", '-Folder', $folder
        $content = Get-Content "$folder\service.conf"
        foreach ($line in @('WORKING_FOLDER=./releases/1.0.0') + $Lines) { $content | Should -Contain $line }
        $content -match 'DATA_FOLDER' | Should -BeNullOrEmpty -Because 'there is no -Data'
    }

    It 'reads 08080 as 8080' {
        $null = Invoke-New 'my-app', '-Program', 'app.exe', '-Port', '08080', '-Folder', $folder
        Get-Content "$folder\service.conf" | Should -Contain 'ENV=PORT=8080'
    }

    It 'says at once that it needs administrator rights' -Skip:([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) {
        Invoke-New 'ptk-missing' 2 | Should -BeLike '*ptk-missing needs administrator rights*Run as administrator*'
        Invoke-New @('my-app', '-Compose', '-Folder', "$env:SystemRoot\System32\ptk-missing") 2 | Should -BeLike '*cannot be written*'
    }

    It 'never overwrites a file' {
        $null = New-Item -ItemType Directory $folder
        Set-Content "$folder\my-app.env" 'A=b'
        $null = Invoke-New 'my-app', '-Compose', '-Folder', $folder
        Get-Content "$folder\my-app.env" | Should -Be 'A=b'
        $before = Read-File "$folder\service.conf"
        Invoke-New @('my-app', '-Image', 'a:1', '-Folder', $folder) 2 | Should -BeLike '*exists already*'
        Read-File "$folder\service.conf" | Should -Be $before
    }

    It 'refuses <Options>' -ForEach @(
        @{ Options = @(); Message = '*Say what my-app is*' }
        @{ Options = '-Image', 'nginx'; Message = '*names no fixed version*' }
        @{ Options = '-Image', 'nginx:latest'; Message = '*names no fixed version*' }
        @{ Options = '-Image', 'localhost:5000/nginx'; Message = '*names no fixed version*such as localhost:5000/nginx:1.2.3*' }
        @{ Options = '-Image', 'a:1', '-Port', '00'; Message = '*is not a port*' }
        @{ Options = '-Image', 'a:1', '-Compose'; Message = '*only one of*' }
        @{ Options = '-Image', 'a:1', '-Port', '99999'; Message = '*is not a port*' }
        @{ Options = '-Program', 'a.exe', '-Port', '80:81'; Message = '*Give one number*' }
        @{ Options = '-Site', 'releases\1'; Message = '*-HostName app.example.com*' }
        @{ Options = '-Site', '.', '-HostName', 'a.example.com'; Message = '*secrets to everybody*' }
        @{ Options = '-Compose', '-Health', 'health'; Message = '*is not an address*' }
    ) {
        Invoke-New (@('my-app', '-Folder', $folder) + $Options) 2 | Should -BeLike $Message
        Test-Path $folder | Should -BeFalse
    }
}

Describe 'toolkit.ps1' {
    It 'shows what it can do' {
        Invoke-Toolkit @() | Should -BeLike 'Runs applications*new NAME*check NAME*install NAME*audit NAME*docs/first-app.md'
    }

    It 'knows <_>' -ForEach '-h', '--help', 'help' { Invoke-Toolkit $_ | Should -BeLike 'Runs applications*' }

    It 'finds service.conf in a folder' {
        $null = Get-ProgramPlan @()
        (Invoke-Toolkit 'show', $work | ConvertFrom-Json).Program | Should -Be "$work\app.exe"
    }

    It 'refuses <Arguments>' -ForEach @(
        @{ Arguments = @('deploy'); Message = "*Unknown command 'deploy'*" }
        @{ Arguments = @('install'); Message = '*Which one?*' }
        @{ Arguments = 'update', 'ptk-missing'; Message = '*Which version?*' }
        @{ Arguments = 'install', 'ptk-missing'; Message = '*is not installed, and there is no*toolkit.ps1* new ptk-missing*' }
        @{ Arguments = 'install', 'ptk-missing', '-Follow'; Message = '*-Follow cannot be used with "install"*' }
        @{ Arguments = 'install', 'Not a name'; Message = '*is not a name*' }
        @{ Arguments = 'check', '.\missing.conf'; Message = '*missing.conf does not exist*' }
    ) {
        Invoke-Toolkit $Arguments 2 | Should -BeLike $Message
    }
}

Describe 'Two at the same time' {
    It 'cannot both have the lock of a service' {
        $PtkRoot = Join-Path $TestDrive 'locks'
        $first = Lock-Service 'app'
        try {
            $first | Should -Not -BeNullOrEmpty
            Lock-Service 'app' | Should -BeNullOrEmpty
            foreach ($other in (Lock-Service 'app' 'update'), (Lock-Service 'app2')) {
                $other | Should -Not -BeNullOrEmpty
                $other.Dispose()
            }
        } finally { $first.Dispose() }
        Get-ChildItem $PtkRoot | Should -BeNullOrEmpty
        $again = Lock-Service 'app'
        $again | Should -Not -BeNullOrEmpty
        $again.Dispose()
    }

    It 'are kept apart by the open lock itself' {
        $PtkRoot = Join-Path $TestDrive 'held'
        $lock = Lock-Service 'app'
        $update = Lock-Service 'app' 'update'
        try {
            Test-HeldLock $lock 'app' | Should -BeTrue
            Test-HeldLock $lock 'app2' | Should -BeFalse
            foreach ($other in $update, $true, 'app', $null, $lock.Name) { Test-HeldLock $other 'app' | Should -BeFalse }
        } finally { foreach ($stream in $lock, $update) { $stream.Dispose() } }
        Test-HeldLock $lock 'app' | Should -BeFalse
        Get-ChildItem $PtkRoot | Should -BeNullOrEmpty
    }
}

Describe 'What the installed service is compared with' {
    It 'is the same in any order, and different with another value' {
        $installed = [pscustomobject]@{ Type = 'program'; Schedule = [pscustomobject]@{ Time = '03:00'; Days = @('Monday'); Kind = 'weekly' }; Arguments = @(); One = @('a') }
        $now = [ordered]@{ Type = 'program'; Schedule = [ordered]@{ Kind = 'weekly'; Time = '03:00'; Days = @('Monday') }; Arguments = @(); One = @('a') }
        Test-SamePlan $installed $now | Should -BeTrue
        foreach ($change in @{ Arguments = @('') }, @{ One = 'a' }, @{ Schedule = $null }, @{ Schedule = @{ Kind = 'weekly'; Time = '03:00'; Days = @('Friday') } }, @{ New = 1 }) {
            $other = [ordered]@{}
            foreach ($key in $now.Keys) { $other[$key] = $now[$key] }
            foreach ($key in $change.Keys) { $other[$key] = $change[$key] }
            Test-SamePlan $installed $other | Should -BeFalse -Because ($change | ConvertTo-Json)
        }
    }
}

Describe 'Waiting for the new version' {
    BeforeAll {
        . (Get-ScriptFunction "$repo\windows\install.ps1" '\AWait-Ready\z')
        $script:logs = Join-Path $TestDrive 'logs'
        $null = New-Item -ItemType Directory $logs
        Mock Get-LogFolder { return $logs }
        Mock Get-RequestFile { return "$logs\request.txt" }
        Mock Start-Sleep { }
        $script:plan = [pscustomobject]@{ Name = 'app'; Type = 'program'; Native = $false; HealthUrl = ''; HealthTimeout = 20 }
    }
    BeforeEach {
        Set-Content "$logs\state.json" '{"State":"stopped","Starts":1}'
        Set-Content "$logs\request.txt" 'start'
        [System.IO.File]::SetLastWriteTimeUtc("$logs\state.json", [DateTime]::UtcNow.AddMinutes(-2))
        [System.IO.File]::SetLastWriteTimeUtc("$logs\request.txt", [DateTime]::UtcNow.AddMinutes(-1))
    }

    # Without this, an update that works was taken back now and then.
    It 'does not take the end of the old one for its own, when it writes its state at this moment' {
        Mock Get-RunState {
            $state = Get-Content "$logs\state.json" | ConvertFrom-Json
            Set-Content "$logs\state.json" '{"State":"running","Starts":1}'
            return $state
        }
        Wait-Ready $plan | Should -BeNullOrEmpty
    }

    It 'counts the time from the start of the program, and not while Windows prepares a new account' {
        $slow = [pscustomobject]@{ Name = 'app'; Type = 'program'; Native = $false; HealthUrl = 'http://127.0.0.1:1/health'; HealthTimeout = 2 }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Mock Get-RunState {
            if ($watch.Elapsed.TotalSeconds -gt 1.5) { Set-Content "$logs\state.json" '{"State":"running","Starts":1}' }
            return Get-Content "$logs\state.json" | ConvertFrom-Json
        }
        Mock Test-Answer { if ($watch.Elapsed.TotalSeconds -lt 2.5) { return 'no answer' } }
        Wait-Ready $slow | Should -BeNullOrEmpty
    }

    It 'notices that it ended' {
        Set-Content "$logs\state.json" '{"State":"stopped","Starts":1}'
        Wait-Ready $plan | Should -Be 'it stopped right after the start'
    }
}

Describe 'The account that a service gets by itself' {
    BeforeAll {
        $script:plan = [pscustomobject]@{ Name = 'app'; Type = 'program'; Account = 'app'; OwnAccount = $true }
        Mock Get-CimInstance { return [pscustomobject]@{ DomainRole = 2 } }
        Mock Get-LocalUser { }
        Mock Get-AccountSid { throw 'Windows does not know this name' }
    }

    It 'is new, or has the mark of the installer' {
        { Assert-Account $plan $null $null } | Should -Not -Throw
        Get-PlanSid $plan | Should -Be ''
        Mock Get-LocalUser { return [pscustomobject]@{ Name = 'app'; SID = 'S-1-5-21-1'; Description = 'toolkit service: app'; Enabled = $true } }
        { Assert-Account $plan $plan $null } | Should -Not -Throw
        Get-PlanSid $plan | Should -Be 'S-1-5-21-1'
    }

    It 'is not one that somebody else has created: <Description>' -ForEach @{ Description = 'Anna' }, @{ Description = 'toolkit service: other' }, @{ Description = 'production-toolkit: runs one program' } {
        Mock Get-LocalUser { return [pscustomobject]@{ Name = 'app'; SID = 'S-1-5-21-1'; Description = $Description; Enabled = $true } }
        Mock Get-AccountSid { return 'S-1-5-21-1' }
        { Assert-Account $plan $null $null } | Should -Throw '*account or a group app on this server*did not create it*ACCOUNT*'
        Get-PlanSid $plan | Should -Be ''
    }

    It 'has no name that belongs to Windows, and may have the one of a user in the domain' {
        Mock Get-LocalUser { }
        Mock Get-AccountSid { if ($Account -match '\\') { throw 'not found' }; return 'S-1-5-18' }
        { Assert-Account $plan $null $null } | Should -Throw '*account or a group app on this server*'
        Mock Get-AccountSid { if ($Account -match '\\') { throw 'not found' }; return 'S-1-5-21-7-7-7-1104' }
        { Assert-Account $plan $null $null } | Should -Not -Throw
    }

    It 'needs no password, and says when it cannot work' {
        $login = New-Object pscredential 'app', (New-Object securestring)
        { Assert-Account $plan $null $login } | Should -Throw '*needs no password*'
        Mock Get-LocalUser { return [pscustomobject]@{ Name = 'app'; SID = 'S-1-5-21-1'; Description = 'toolkit service: app'; Enabled = $false } }
        { Assert-Account $plan $plan $null } | Should -Throw '*switched off*Enable-LocalUser*'
        Mock Get-CimInstance { return [pscustomobject]@{ DomainRole = 5 } }
        { Assert-Account $plan $null $null } | Should -Throw '*domain controller*ACCOUNT=DOMAIN\app$*'
        Mock Get-CimInstance { return [pscustomobject]@{ DomainRole = 2 } }
        Mock Import-AccountCode { throw 'not in this language mode' }
        { Assert-Account $plan $null $null } | Should -Throw '*does not allow compiled code*ACCOUNT*not in this language mode*'
    }

    It 'has a password that Windows takes, whatever its name is' {
        . (Get-ScriptFunction "$repo\windows\accounts.ps1" '\ANew-RandomPassword\z')
        $all = foreach ($i in 1..20) { [Net.NetworkCredential]::new('', (New-RandomPassword)).Password }
        # A name starts with a letter and has no exclamation mark, so no name of three characters is in there.
        foreach ($one in $all) { $one | Should -Match '\Aa!Z![0-9]{44}\z' }
        @($all | Sort-Object -Unique).Count | Should -Be 20
    }

    It 'is compiled by this PowerShell' {
        Import-AccountCode
        # A number that no account has, and a password for nobody: Windows answers with an error, and nothing changes.
        [PtkAccounts]::TryPassword('ptk-nobody', $env:COMPUTERNAME, 'x', 4) | Should -Not -Be 0
    }

    It 'is not in the plan of a service from before, which runs as LOCAL SERVICE' {
        Test-OwnAccount ([pscustomobject]@{ Name = 'app'; Account = 'LOCAL SERVICE' }) | Should -BeFalse
    }
}

Describe 'The file with the secrets' {
    BeforeEach {
        $secret = Join-Path $TestDrive "$([guid]::NewGuid()).env"
        Set-Content $secret 'A=b'
        # Nothing from the folder above, and one right on the file itself
        $null = icacls.exe $secret /inheritance:r /grant '*S-1-5-32-544:F' '*S-1-5-18:F' "*$(Get-MySid):F"
        $script:service = [pscustomobject]@{ Name = 'app'; Type = 'program'; Account = 'LOCAL SERVICE'; Folder = "$TestDrive"; WorkingFolder = "$TestDrive"; SecretFile = $secret }
    }

    It 'is closed for others by the command that the note shows' {
        $null = icacls.exe $service.SecretFile /grant '*S-1-5-32-545:R' '*S-1-5-32-546:R'
        $readers = Get-SecretReader $service
        ($readers.Names -split ', ').Count | Should -Be 2
        foreach ($command in $readers.Commands) { $null = cmd.exe /c $command }
        $null = icacls.exe $service.SecretFile /grant "*$(Get-MySid):F"
        Get-SecretReader $service | Should -BeNullOrEmpty
        { Assert-SecretAccess $service } | Should -Not -Throw
    }

    It 'must be open for the account of a program' {
        { Assert-SecretAccess $service } | Should -Throw '*LOCAL SERVICE cannot read*icacls*S-1-5-19:R*'
        $service.Account = 'SYSTEM'
        { Assert-SecretAccess $service } | Should -Not -Throw
        $service.Account = 'LOCAL SERVICE'
        # The rights of the folder reach the file, and the installer gives them.
        $null = icacls.exe $service.SecretFile /inheritance:e
        { Assert-SecretAccess $service } | Should -Not -Throw
        $service.Type = 'docker'
        $null = icacls.exe $service.SecretFile /inheritance:r
        { Assert-SecretAccess $service } | Should -Not -Throw
    }
}

Describe 'The folder of the application' {
    BeforeAll {
        . (Join-Path $repo 'windows\audit-checks.ps1')
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $script:above = Join-Path $TestDrive 'above'
        $script:app = Join-Path $above 'app'
        $null = New-Item -ItemType Directory $app
        $null = icacls.exe $above /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' "*${me}:(OI)(CI)F"
    }

    It 'is not closed when a group of programs can read it: <Sid>' -ForEach @{ Sid = 'S-1-5-32-568' }, @{ Sid = 'S-1-5-3' }, @{ Sid = 'S-1-5-6' } {
        (Test-ProgramReader $app $app 'LOCAL SERVICE').Kind | Should -Be 'ok'
        $null = icacls.exe $app /grant "*${Sid}:(OI)(CI)RX"
        try {
            $check = Test-ProgramReader $app $app 'LOCAL SERVICE'
            $check.Text | Should -BeLike 'Other programs of this server can read the program: *'
            "$($check.Todo)" | Should -BeLike "*/remove:g `"``*$Sid`"*"
            $null = icacls.exe $app /grant '*S-1-5-32-545:(OI)(CI)RX'
            (Test-ProgramReader $app $app 'LOCAL SERVICE').Text | Should -BeLike 'Every user of this server can read the program: *, *'
        } finally { $null = icacls.exe $app /remove:g "*$Sid" '*S-1-5-32-545' }
    }

    It 'gets a command when somebody else owns the folder above' {
        { Assert-FolderSafety $app $app } | Should -Not -Throw
        Mock Get-OwnerSid { if ($Path -eq $above) { 'S-1-5-32-545' } else { 'S-1-5-32-544' } }
        foreach ($folder in $app, '') {
            { Assert-FolderSafety $app $folder } | Should -Throw "*Other users can change*$above  <-  *icacls `"$above`" /setowner `"``*S-1-5-32-544`"*"
        }
        # The folder of the application itself is fine, so there is no command for it.
        $message = try { Assert-FolderSafety $app $app } catch { $_.Exception.Message }
        $message | Should -Not -BeLike "*icacls `"$app`"*"
    }
}

Describe 'HEALTH_URL of a site' {
    It 'follows the site, but not to another one: <Answers>' -ForEach @(
        @{ Answers = @('200 '); From = 'https'; Problem = '' }
        @{ Answers = '302 https://app.example.com/start', '200 '; From = 'https'; Problem = '' }
        @{ Answers = @('302 https://login.example.com/oauth?client=1'); From = 'https'; Problem = '*leads to https://login.example.com/oauth. Name an address*' }
        @{ Answers = @('302 https://app.example.com:8443/'); From = 'https'; Problem = '*leads to https://app.example.com:8443/*' }
        @{ Answers = @('302 https://app.example.com/') * 5; From = 'https'; Problem = '*never answers*' }
        @{ Answers = '301 http://app.example.com/start', '200 '; From = 'https'; Problem = '' }
        @{ Answers = @('302 ftp://app.example.com/'); From = 'https'; Problem = '*leads to ftp://app.example.com/. Name an address*' }
        @{ Answers = @('302 file://app.example.com/share'); From = 'https'; Problem = '*leads to file://app.example.com/share. Name an address*' }
        @{ Answers = '301 http://app.example.com/start', '200 '; From = 'http'; Problem = '' }
        @{ Answers = @('301 https://app.example.com/health'); From = 'http'; Problem = '*leads to https://app.example.com/health, but the site has no CERTIFICATE.*' }
        @{ Answers = @('404 '); From = 'https'; Problem = '*answers with the error 404' }
        @{ Answers = @('000 '); From = 'https'; Problem = '*does not answer' }
    ) {
        $script:queue = New-Object System.Collections.Queue (, $Answers)
        Mock Invoke-Tool { [pscustomobject]@{ Code = 0; Output = $queue.Dequeue(); Error = '' } }
        $plan = [pscustomobject]@{ Type = 'iis'; HostName = 'app.example.com'; HealthUrl = "${From}://app.example.com/health"; Certificate = $(if ($From -eq 'https') { 'AB' } else { '' }) }
        $result = Test-Answer $plan
        Should -Invoke Invoke-Tool -Times $Answers.Count -Exactly -ParameterFilter { "$Arguments" -like '* --proto =http,https *' }
        if ($Problem) { $result | Should -BeLike $Problem } else { $result | Should -BeNullOrEmpty }
    }
    It 'asks this server, also at another port: <Port>' -ForEach @{ Port = 80 }, @{ Port = 8443 } {
        $script:queue = New-Object System.Collections.Queue (, @("302 https://app.example.com:$Port/start", '200 '))
        Mock Invoke-Tool { [pscustomobject]@{ Code = 0; Output = $queue.Dequeue(); Error = '' } }
        Test-Answer ([pscustomobject]@{ Type = 'iis'; HostName = 'app.example.com'; HealthUrl = "https://app.example.com:$Port/health"; Certificate = 'AB' }) | Should -BeNullOrEmpty
        foreach ($expected in 80, 443, $Port) {
            Should -Invoke Invoke-Tool -Times 2 -Exactly -ParameterFilter { $at = [array]::IndexOf($Arguments, "app.example.com:${expected}:127.0.0.1"); $at -gt 0 -and $Arguments[$at - 1] -eq '--resolve' }
        }
    }
}

Describe 'HEALTH_URL of a program' {
    It 'tells an answer with an error from no answer' {
        $url = "http://127.0.0.1:$(Get-FreePort)/"
        $plan = [pscustomobject]@{ Type = 'program'; HealthUrl = "${url}health" }
        Test-Answer $plan | Should -Be "${url}health does not answer"
        $server = Start-WebServer $url { param($Calls) if ($Calls[-1] -eq '/health') { 404 } else { 200 } }
        try {
            Test-Answer $plan | Should -Be "${url}health answers with the error 404"
            $plan.HealthUrl = $url
            Test-Answer $plan | Should -BeNullOrEmpty
        } finally { $server.Listener.Close() }
    }
}

Describe 'The rights of a site' {
    # iis.ps1 always runs in Windows PowerShell.
    It 'are given for its folders, and are gone after its removal' -Skip:($PSVersionTable.PSVersion.Major -ne 5) {
        # Only the functions, because the script itself loads the library of IIS.
        . (Get-ScriptFunction "$repo\windows\iis.ps1" '-SiteAccess$')
        $root = Join-Path $TestDrive 'rights'
        $null = New-Item -ItemType Directory "$root\releases\1", "$root\releases\2", "$root\data"
        $plan = [pscustomobject]@{ Account = 'IIS AppPool\ptk-missing'; SiteFolder = "$root\releases\1"; WritablePaths = @("$root\data") }
        $sid = Get-AccountSid $plan.Account
        $find = { foreach ($path in "$root\releases\1", "$root\releases\2", "$root\data") { Get-Rule $path $sid | ForEach-Object { "$($_.FileSystemRights)" } } }
        $count = { param($Path) @(Get-Rule $Path $sid).Count }
        Grant-SiteAccess $plan
        $plan.SiteFolder = "$root\releases\2"
        Grant-SiteAccess $plan
        & $find | Should -Be 'ReadAndExecute, Synchronize', 'ReadAndExecute, Synchronize', 'Modify, Synchronize'
        Revoke-SiteAccess $plan | Should -BeNullOrEmpty
        & $find | Should -BeNullOrEmpty

        # Next to a folder that is not in "releases", there are the folders of others.
        $plan.SiteFolder = "$root\site"
        $null = New-Item -ItemType Directory "$root\site", "$root\other"
        $other = [pscustomobject]@{ Account = $plan.Account; SiteFolder = "$root\other"; WritablePaths = @("$root\site") }
        Grant-SiteAccess $other
        Revoke-SiteAccess $plan | Should -BeNullOrEmpty
        & $count "$root\site" | Should -Be 0
        & $count "$root\other" | Should -Be 1

        # One that has no rights to read is named, with a command that works, and the others are done.
        $plan.SiteFolder = "$root\releases\1"
        Grant-SiteAccess $plan
        $plan.WritablePaths = 'Alias:\', "$root\data"
        $notes = @(Revoke-SiteAccess $plan)
        $notes.Count | Should -Be 1
        $notes[0] | Should -BeLike '*could still have rights on Alias:\: *'
        & $find | Should -BeNullOrEmpty
        & ([scriptblock]::Create(($notes[0] -split 'with: ')[1].Replace('Alias:\', "$root\other")))
        & $count "$root\other" | Should -Be 0
    }
}

Describe 'What IIS needs' {
    It 'has one command for a server and one for Windows 11' {
        Mock Get-CimInstance { [pscustomobject]@{ ProductType = 3 } }
        Get-FeatureCommand | Should -Be 'Install-WindowsFeature Web-Server, Web-Default-Doc, Web-Static-Content, Web-Http-Errors, Web-AppInit, Web-WebSockets, Web-Mgmt-Console'
        Mock Get-CimInstance { [pscustomobject]@{ ProductType = 1 } }
        Get-FeatureCommand 'Web-WebSockets' | Should -Be 'Enable-WindowsOptionalFeature -Online -All -FeatureName IIS-WebSockets'
    }

    It 'is asked for when a service is missing' {
        Mock Test-Path { $true }
        Mock Get-Service { }
        { Assert-WebServer ([pscustomobject]@{ Name = 'app' }) $null } | Should -Throw '*the service WAS is missing*'
    }

    It 'is a note, and no reason to stop, when the feature for the error pages of web.config is missing' {
        Mock Test-Path { $true }
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Get-NetTCPConnection { }
        Mock Get-CimInstance { [pscustomobject]@{ ProductType = 3 } }
        $modules = @('ApplicationInitializationModule', 'StaticFileModule', 'DefaultDocumentModule')
        Mock Invoke-IisTool { [pscustomobject]@{ Modules = $modules; Sites = @(); Pools = @() } }
        Mock Write-Host { $script:note = "$Object" }
        $site = "$work\releases\1.0.0"
        $null = New-Item -ItemType Directory $site -Force
        $page = '<httpErrors><error statusCode="404" path="/index.html" responseMode="ExecuteURL" /></httpErrors>'
        foreach ($case in @(
                @{ Xml = '<httpErrors existingResponse="PassThrough" />'; Extra = @(); Note = '' }
                @{ Xml = $page; Extra = @(); Note = 'NOTE: *httpErrors*Install-WindowsFeature Web-Http-Errors' }
                @{ Xml = $page; Extra = @('CustomErrorModule'); Note = '' }
            )) {
            $script:note = ''
            $modules = @('ApplicationInitializationModule', 'StaticFileModule', 'DefaultDocumentModule') + $case.Extra
            Set-Content "$site\web.config" "<configuration><system.webServer>$($case.Xml)</system.webServer></configuration>"
            try { Assert-WebServer (Get-SitePlan @()) $null } finally { Remove-Item "$site\web.config" }
            $note | Should -BeLike $case.Note
        }
    }

    It 'includes a certificate for the name' {
        $plan = [pscustomobject]@{ Certificate = 'AB'; HostName = 'app.example.com' }
        $certificate = [pscustomobject]@{ HasPrivateKey = $true; NotAfter = [DateTime]::Now.AddDays(9); Subject = 'CN=old'; DnsNameList = @() }
        Mock Get-Item { $certificate }
        Mock Write-Host { $script:note = "$Object" }
        $script:note = ''
        Assert-Certificate $plan
        $note | Should -BeLike '*is for CN=old, without a DNS name, and not for app.example.com*'
        $script:note = ''
        $certificate.DnsNameList = @([pscustomobject]@{ Punycode = '*.example.com' })
        Assert-Certificate $plan
        $note | Should -BeNullOrEmpty
        $certificate.HasPrivateKey = $false
        { Assert-Certificate $plan } | Should -Throw '*no private key*'
    }
}

Describe 'Command lines' {
    It 'brings every argument to the program unchanged' {
        $arguments = 'plain', 'a b', '', 'say "hi"', 'C:\path with space\', 'a\\"b', '\\server\share', 'tab	x', '100% ^& $x'
        $script = "$TestDrive\show.ps1"
        # powershell.exe takes its arguments apart with the same rules as nearly every Windows program
        Set-Content $script '[Environment]::GetCommandLineArgs() | Select-Object -Skip 5 | ForEach-Object { "[$_]" }'
        $exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $result = Invoke-Tool $exe (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $arguments)
        # GetCommandLineArgs starts with the program, so the first of the five skipped ones is powershell.exe itself
        $result.Output -split '\r?\n' | Select-Object -Skip 1 | Should -Be ($arguments | ForEach-Object { "[$_]" })
    }
}

Describe 'Scripts' {
    It 'are ASCII, because Windows PowerShell 5.1 misreads anything else' {
        foreach ($file in Get-ChildItem "$repo\windows\*", "$repo\by-hand\windows\*", "$repo\toolkit.ps1", "$repo\pipeline\*.ps1") {
            Read-File $file.FullName | Should -Not -Match '[^\x00-\x7F]' -Because $file.Name
        }
    }

    # A function gets what it needs as a parameter and returns what it found. What it changes outside of itself is hard to follow, and a
    # variable with $global: stays in the window of whoever ran the script.
    It 'have no variable that is shared with $global: or $script:' {
        $find = {
            param($Ast)
            $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | Where-Object {
                # The exit code for whoever started a script can only be set this way.
                ($_.VariablePath.IsGlobal -or $_.VariablePath.IsScript) -and $_.VariablePath.UserPath -ne 'global:LASTEXITCODE'
            } | ForEach-Object { $_.Extent.Text }
        }
        $sample = 'function A { $script:B = "$global:C"; $global:LASTEXITCODE = 1; ${script:D}++; ''$script:E'' } # $script:F'
        & $find ([System.Management.Automation.Language.Parser]::ParseInput($sample, [ref]$null, [ref]$null)) | Should -Be '$script:B', '$global:C', '${script:D}'

        $files = @(Get-ChildItem "$repo\windows", "$repo\by-hand\windows", "$repo\pipeline", "$repo\reverse-proxy" -Recurse -Filter *.ps1) + @(Get-Item "$repo\toolkit.ps1")
        $files.Count | Should -BeGreaterThan 20
        foreach ($file in $files) {
            & $find ([System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)) | Should -BeNullOrEmpty -Because $file.Name
        }
    }

    # The pipeline runs these files tag by tag. A test without one of its tags would never run, and nobody would notice.
    It 'have a tag that the pipeline runs: <_>' -ForEach 'Services', 'ByHand' {
        $parts = [regex]::Match((Read-File "$repo\.github\workflows\ci.yml"), '(?m)^ +part: \[(.+)\]').Groups[1].Value -split ', *'
        $groups = @([regex]::Matches((Read-File "$PSScriptRoot\$_.Tests.ps1"), "(?m)^Describe '([^']+)'(?: -Tag (\w+))? \{"))
        $groups.Count | Should -BeGreaterThan 1
        foreach ($group in $groups) { $group.Groups[2].Value | Should -BeIn $parts -Because $group.Groups[1].Value }
    }

    # ByHand.Tests.ps1 runs them, but only on the build machine.
    It 'are written without a mistake in docs/by-hand/<_>, and a test runs them' -ForEach 'iis.md', 'windows-service.md', 'go-live-windows.md' {
        . "$PSScriptRoot\guide.ps1"
        $test = Read-File "$PSScriptRoot\ByHand.Tests.ps1"
        $blocks = @(Get-GuideBlock "$repo\docs\by-hand\$_")
        $blocks.Count | Should -BeGreaterThan 10
        foreach ($block in $blocks) {
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseInput($block.Text, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty -Because "$($block.Name), line $($block.Line)"
            # Windows PowerShell prints all of them with the columns of the first one, so the others are empty lines. Format-Table is not.
            $printed = @([System.Management.Automation.Language.Parser]::ParseInput($block.Text, [ref]$null, [ref]$null).EndBlock.Statements |
                    Where-Object { $_ -is [System.Management.Automation.Language.PipelineAst] -and $_.PipelineElements[-1].Extent.Text -match '^Select-Object (?!-)' })
            $printed.Count | Should -BeLessThan 2 -Because "$($block.Name), line $($block.Line) prints different columns"
            $block.Text | Should -Not -Match '[^\x00-\x7F]' -Because "$($block.Name), line $($block.Line)"
            $test.Contains("'$($block.Heading)'") | Should -BeTrue -Because "ByHand.Tests.ps1 has to run what is below '$($block.Heading)'"
        }
        # At its end, each of the three guides fails there when a block was neither run nor named with a reason.
        [regex]::Matches($test, '(?m)^        Assert-Complete @\{').Count | Should -Be 3
    }
    # Some of these files only run on the build machine, where a wrong name would show up late.
    It 'use only commands that exist: <_>' -ForEach 'ByHand', 'IisApp', 'Iis', 'Services', 'Run', 'Scripts' {
        $file = "$PSScriptRoot\$_.Tests.ps1"
        $parse = { param($Path) [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null) }
        $find = { param($Ast, $Type) $Ast.FindAll({ $args[0] -is $Type }.GetNewClosure(), $true) }
        $test = & $parse $file
        # What it loads with a dot in front, and what it defines itself
        $loaded = @([regex]::Matches($test.Extent.Text, '(?m)^\s*\. \(Join-Path \$(\w+) ''([^'']+)''\)') | ForEach-Object { Join-Path $(if ($_.Groups[1].Value -eq 'repo') { $repo } else { $PSScriptRoot }) $_.Groups[2].Value })
        # The helpers of the tests are looked at too, because most of them also run only there.
        $names = @($file) + ($loaded -like "$PSScriptRoot\*") | ForEach-Object { & $find (& $parse $_) ([System.Management.Automation.Language.CommandAst]) } | ForEach-Object { $_.GetCommandName() } |
            Where-Object { $_ -match '^[A-Za-z]+-[A-Za-z]+$' } | Sort-Object -Unique
        # Scripts.Tests.ps1 takes some functions out of these.
        if ($_ -eq 'Scripts') { $loaded += "$PSScriptRoot\stubs.ps1", "$repo\by-hand\windows\backup.ps1", "$repo\by-hand\windows\shared.ps1" }
        $defined = @($file) + $loaded | ForEach-Object { & $find (& $parse $_) ([System.Management.Automation.Language.FunctionDefinitionAst]) } | ForEach-Object { $_.Name }
        $names.Count | Should -BeGreaterThan 5
        # Functions without a module come from this file here, and the other one does not have them.
        $names | Where-Object { $defined -notcontains $_ -and -not (Get-Command $_ -ErrorAction SilentlyContinue | Where-Object Source) } | Should -BeNullOrEmpty
    }
}
