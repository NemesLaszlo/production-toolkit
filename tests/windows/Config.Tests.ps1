# How service.conf is read and what the plan looks like. Needs no administrator rights and no Docker.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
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
}

Describe 'service.conf' {
    It 'gives a program an account with few rights' {
        $plan = Get-ProgramPlan 'ARGUMENT=--port', 'ARGUMENT=5000'
        $plan.Program | Should -Be "$work\app.exe"
        $plan.Arguments | Should -Be '--port', '5000'
        $plan.Account | Should -Be 'LOCAL SERVICE'
        (Get-ProgramPlan 'NATIVE_SERVICE=yes').Account | Should -Be 'NT SERVICE\app'
    }

    It 'does not print what is in a Compose file' {
        $null = New-Item -ItemType Directory "$work\print" -Force
        Set-Content "$work\print\compose.yaml" 'services: {} # secret-in-compose'
        Set-Content "$work\print\service.conf" 'NAME=app', 'TYPE=compose'
        $output = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\..\..\windows\install.ps1" -Config "$work\print\service.conf" -Print
        "$output" | Should -BeLike '*not shown*'
        "$output" | Should -Not -BeLike '*secret-in-compose*'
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
        @{ Line = 'IMAGE=nginx'; Message = '*IMAGE cannot be used with TYPE=program*' }
        @{ Line = 'JOB_TIMEOUT=5'; Message = '*needs SCHEDULE*' }
        @{ Line = 'WRITABLE_PATH=.'; Message = '*contains the program or service.conf*' }
        @{ Line = 'SCHEDULE=*/5 * * * *'; Message = '*is not understood*' }
        @{ Line = 'SCHEDULE=daily 24:00'; Message = '*is not understood*' }
        @{ Line = 'SCHEDULE=every 100h'; Message = '*is not understood*' }
    ) {
        { Get-ProgramPlan $Line } | Should -Throw $Message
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
        @{ Line = 'DOCKER_OPTION=-lservice-deployment-toolkit.service=other'; Message = '*the toolkit manages it*' }
        @{ Line = 'DOCKER_OPTION=--label-file=x'; Message = '*the toolkit manages it*' }
        @{ Line = 'ACCOUNT=SYSTEM'; Message = 'ACCOUNT cannot be used with TYPE=docker*' }
        @{ Line = 'DESCRIPTION=C:\data\'; Message = '*must not end with a backslash*' }
        @{ Line = 'DOCKER_OPTION=memory=1g'; Message = '*must start with a hyphen*' }
    ) {
        { Get-DockerPlan $Line } | Should -Throw $Message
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
        foreach ($file in Get-ChildItem "$repo\windows\*.ps1") {
            [System.IO.File]::ReadAllText($file.FullName) | Should -Not -Match '[^\x00-\x7F]' -Because $file.Name
        }
    }
}
