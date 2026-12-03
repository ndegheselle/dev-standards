# Deployeur: deploys, migrates, checks and restores the project described by a .deploy file (JSON, see
# deploy.schema.json). Unifies deploy.ps1 and deploy-app.ps1 (One) and deploy-bmc.ps1 (Roederer_CartesTP).
# A missing argument is asked through a menu. Run with -h for every option.
#
#   .\Deployeur.ps1                                                     # menus for everything
#   .\Deployeur.ps1 deploy -Environment rec                             # the only .deploy file of the current folder
#   .\Deployeur.ps1 deploy Company.Worker.deploy -Environment test,rec -Change patch
#   .\Deployeur.ps1 migrate -Environment rec                            # pending database migrations only
#   .\Deployeur.ps1 doctor                                              # checks every environment, changes nothing
#   .\Deployeur.ps1 restore Company.Worker.deploy -Environment prod -Backup latest
#
# Requirements: git; .NET SDK (SDK-style projects) or Visual Studio (old-style projects, MSBuild through vswhere).
# Remote types: WinRM to the servers, admin rights there, WebAdministration module for iis, 7-Zip on the servers
# (otherwise .NET zip backups). Databases: SQL Server, reachable from this machine.
# Written for Windows PowerShell 5.1: no ternary, no ?? operator.

[CmdletBinding()]
param(
    [Parameter(Position = 0)][ValidateSet('deploy', 'migrate', 'doctor', 'restore')][string] $Command,
    # Paths to the .deploy files. Default: the only *.deploy file of the current folder, otherwise a menu.
    [Parameter(Position = 1)][string[]] $DeployFile,
    [ValidateSet('test', 'rec', 'prod')][string[]] $Environment,
    [ValidateSet('major', 'minor', 'patch', 'overwrite')][string] $Change = 'minor',
    [switch] $NoTag,
    [string[]] $Server,
    [string] $Backup,
    [pscredential] $Credential,
    [switch] $CurrentIdentity,
    [switch] $KillBlocking,
    [switch] $Yes,
    [Alias('h')][switch] $Help
)

$ErrorActionPreference = 'Stop'
$isOverwrite = $Change -eq 'overwrite'
$knownEnvironments = @('test', 'rec', 'prod')
$backupsToKeep = 10   # backups kept in bak\ on each server
$commandDescriptions = [ordered]@{
    deploy  = 'bump, build, migrate, deliver, commit and tag'
    migrate = 'apply the pending database migrations only'
    doctor  = 'check settings, folders, servers and databases, change nothing'
    restore = 'put a backup back on the servers'
}
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function Show-Help {
    Write-Host @'

Deployeur.ps1 - deploys, migrates, checks and restores the project described by a .deploy file

USAGE
  .\Deployeur.ps1 [[-Command] <deploy|migrate|doctor|restore>] [[-DeployFile] <file.deploy>[,...]] [options]

  A missing command, .deploy file, environment, server (restore) or backup is asked through a menu.
  Without a console (CI, redirected input) it is refused instead.

  Several .deploy files run one after the other, each with its own version, commit and tags. A failure is
  reported and the next file still runs; a summary ends the run, which fails if any file failed. Passwords and
  the PROD confirmation are asked once for the whole run. Cancelling (q, no password) stops every file.

COMMANDS
  deploy    Bump, build, migrate, deliver, commit and tag. See PIPELINE.
  migrate   Applies the pending database migrations only.
  doctor    Checks the .deploy file, project, tools, git, folders, servers and databases, and shows what deploy
            would do. Changes nothing. Checks every environment of the .deploy file unless -Environment is given.
  restore   Puts a backup of bak\ back on the servers (service, iis, application with servers): stop, back up
            the current files, replace, start, verify. The database is not rolled back: migrations are forward only.

PARAMETERS
  -DeployFile <list>      .deploy files (JSON). The name without extension is the id used in tags.
                          Default: the only *.deploy file of the current folder, otherwise a menu (several allowed).
                          -Environment and the other options apply to every file.
  -Environment <list>     test, rec, prod. Several allowed (not for restore), run in that order.
                          Each one must be defined in the "environments" section of the .deploy file.
  -Change <part>          deploy, doctor: major, minor (default), patch or overwrite.
                          major, minor, patch bump that part of the version, lower parts reset.
                            dayVersionFormat false: 1.4.2 -> major 2.0.0, minor 1.5.0, patch 1.4.3
                            dayVersionFormat true : {major}.{yy}.{MMdd}.{minor}
                              major       -> major + 1, today, 0
                              minor/patch -> today; minor + 1 on the same day, otherwise 0
                          overwrite redeploys the current version: no bump, no commit, no tag. Replaces an
                          existing version folder or package.
  -NoTag                  deploy: does not create or push tags. The bump is still committed and pushed.
  -Backup <name|latest>   restore: file name of the backup in bak\ (one server), or latest on each server.
  -h, -Help               Shows this help.

  Environments with servers only (service, iis, application with "servers"):
  -Server <list>          Restricts to these servers (they must be listed in the environment).
  -Credential <cred>      Account for every environment, instead of asking the password of "user".
  -CurrentIdentity        Connects with the current Windows identity, asks no password.
  -KillBlocking           service, application: kills the processes still running from the folder instead of
                          refusing.

  -Yes                    Skips the prod confirmation (type PROD).

DATABASE
  An environment with "database": { "server", "name", "user" } gets the scripts of migrationsPath (default
  db/migrations, next to the .deploy file), named yyyymmdd_hhmm_name.sql and applied in name order. Each script
  is split on GO lines, runs in one transaction and is recorded in dbo.MigrationJournal. Without "user" the
  current Windows identity connects (integrated security), with it the SQL password is asked.

PIPELINE (deploy)
  1. Bump the version in the csproj (or Properties\AssemblyInfo.cs for old-style projects). Skipped with -Change overwrite.
  2. Build: nuget -> pack, application -> build, service/iis -> publish (FolderProfile.pubxml when present).
     application with "selfContained": true -> publish --self-contained for "runtime" (default win-x64).
  3. Stage per environment: copy the output, remove the other environments' config files, copy
     App.<env>.config (application) or appsettings.<env>.json (service, iis) over the active file, check the
     built version. Skipped for nuget, and when the project has no environment config file.
  4. Per environment, stop at the first failure:
     a. Migrate the database, when the environment has one.
     b. Deliver:
         nuget       copy the .nupkg to the feed folder, or dotnet nuget push to an http(s) feed
         application copy to deployPath ({version} placeholder allowed)
         application with "servers": per server, like a service with nothing to stop or start: refuse if a
                     process runs from deployPath, back up into bak\, replace
         service/iis per server: stop, back up into bak\, replace, start, verify
  5. Commit and push the bump, if at least one environment was delivered. Otherwise the bump is undone.
  6. Tag {id}/{environment}/v{version} for each delivered environment, and push the tags.

EXAMPLES
  .\Deployeur.ps1
  .\Deployeur.ps1 deploy -Environment rec
  .\Deployeur.ps1 deploy Company.Worker.deploy -Environment test,rec -Change patch
  .\Deployeur.ps1 deploy Company.Api.deploy,Company.Worker.deploy -Environment rec
  .\Deployeur.ps1 deploy Company.Api.deploy -Environment prod -Server srv-prod-01
  .\Deployeur.ps1 deploy Company.Desktop.deploy -Environment prod -Change overwrite -Yes
  .\Deployeur.ps1 migrate Company.Api.deploy -Environment test,rec
  .\Deployeur.ps1 doctor Company.Core.deploy
  .\Deployeur.ps1 restore Company.Worker.deploy -Environment prod -Backup latest

The .deploy format is described in deploy.schema.json, next to this script.

'@
}

# --- Helpers -----------------------------------------------------------------------------------------------------

# Latin-1 maps bytes 1:1: whatever the file encoding (UTF-8 with or without BOM, ANSI), it is written back unchanged
# outside the ASCII version strings that are replaced.
$latin1 = [Text.Encoding]::GetEncoding(28591)
function Read-Latin1([string] $path) { [IO.File]::ReadAllText($path, $latin1) }

function Write-Step([string] $text) { Write-Host "`n=== $text ===" -ForegroundColor Cyan }

# Git writes progress on stderr: under 'Stop' Windows PowerShell would turn it into a terminating error.
# Arguments as an array: PowerShell would swallow a bare -- passed to a function.
function Invoke-Git([string[]] $Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & git -C $script:repoDir @Arguments 2>&1 | ForEach-Object { "$_" }
        [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Output = (@($output) -join "`n").Trim() }
    }
    finally { $ErrorActionPreference = $previous }
}

# 1.26.0925.0, 1.26.925.0 and 1.26.925 written by different tools are the same version.
function ConvertTo-ComparableVersion([string] $version) {
    try {
        $parts = @($version.Trim() -split '\.' | ForEach-Object { [int]$_ })
        while ($parts.Count -lt 4) { $parts += 0 }
        ($parts[0..3]) -join '.'
    }
    catch { $version }
}

# --- Menus -------------------------------------------------------------------------------------------------------

function Test-Interactive { [Environment]::UserInteractive -and -not [Console]::IsInputRedirected }

# Numbered menu, returns the chosen items. A single item is taken without asking. $Default is a 1-based index.
function Read-Choice([string] $Title, [object[]] $Items, [scriptblock] $Label = { "$_" }, [switch] $Multiple, [int] $Default = 0) {
    if ($Items.Count -eq 1) {
        Write-Host "$Title : $($Items[0] | ForEach-Object $Label)"
        return $Items
    }
    if (-not (Test-Interactive)) { throw "$Title is required: pass it as a parameter (no console to ask)." }

    Write-Host "`n$Title" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Items.Count; $i++) { Write-Host ('  {0,2}) {1}' -f ($i + 1), ($Items[$i] | ForEach-Object $Label)) }
    $hint = "1-$($Items.Count)"
    if ($Multiple) { $hint += ', several separated by commas, a = all' }
    if ($Default) { $hint += ", Enter = $Default" }

    while ($true) {
        $answer = "$(Read-Host "Choice ($hint, q = quit)")".Trim()
        if ($answer -eq 'q') { throw [OperationCanceledException]::new('Cancelled.') }
        if (-not $answer -and $Default) { $answer = "$Default" }
        if ($Multiple -and $answer -eq 'a') { return $Items }
        $parts = @($answer -split ',' | ForEach-Object { $_.Trim() })
        $numbers = @($parts | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ } | Where-Object { $_ -ge 1 -and $_ -le $Items.Count })
        if ($numbers.Count -eq $parts.Count -and ($Multiple -or $numbers.Count -eq 1)) {
            return @($numbers | Sort-Object -Unique | ForEach-Object { $Items[$_ - 1] })
        }
        Write-Host 'Invalid choice.' -ForegroundColor Yellow
    }
}

# Asked once per run, even with several .deploy files.
$script:prodConfirmed = $false
function Confirm-Production([string[]] $envNames) {
    if ($envNames -notcontains 'prod' -or $Yes -or $script:prodConfirmed) { return }
    if (-not (Test-Interactive)) { throw 'Production included: add -Yes to confirm (no console to ask).' }
    if ((Read-Host "`nProduction included. Type PROD to confirm") -ne 'PROD') { throw [OperationCanceledException]::new('Cancelled.') }
    $script:prodConfirmed = $true
}

# --- Settings and project ----------------------------------------------------------------------------------------

# All refused up front when one is missing: nothing runs on a typo.
function Find-DeployFiles([string[]] $paths) {
    if ($paths) {
        foreach ($path in $paths) {
            if (-not (Test-Path $path -PathType Leaf)) { throw "Deploy file not found: $path" }
        }
        return @($paths | ForEach-Object { (Resolve-Path $_).Path } | Select-Object -Unique)
    }
    $found = @(Get-ChildItem -Path (Get-Location) -Filter '*.deploy' -File | Where-Object Extension -eq '.deploy')
    if ($found.Count -eq 0) { throw "No .deploy file in $(Get-Location). Pass one with -DeployFile." }
    @(Read-Choice 'Deploy files' $found { $_.Name } -Multiple | ForEach-Object { $_.FullName })
}

# Checks what deploy.schema.json requires, so that a typo is refused before anything is built.
function Read-DeploySettings([string] $file) {
    $leaf = Split-Path $file -Leaf
    try { $json = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "${leaf}: invalid JSON ($($_.Exception.Message))." }

    $names = @($json.PSObject.Properties.Name)
    $unknown = @($names | Where-Object { @('$schema', 'deployVersion', 'type', 'targetPath', 'dayVersionFormat', 'selfContained', 'runtime', 'migrationsPath', 'environments') -notcontains $_ })
    if ($unknown.Count) { throw "${leaf}: unknown properties: $($unknown -join ', ')." }
    foreach ($required in 'type', 'targetPath', 'environments') {
        if ($names -notcontains $required) { throw "${leaf}: '$required' is required." }
    }
    if ($null -ne $json.deployVersion -and $json.deployVersion -ne 1) { throw "${leaf}: deployVersion $($json.deployVersion) is not supported (1 only)." }
    if (@('nuget', 'application', 'service', 'iis') -notcontains $json.type) { throw "${leaf}: type '$($json.type)' must be nuget, application, service or iis." }
    if ($null -ne $json.dayVersionFormat -and $json.dayVersionFormat -isnot [bool]) { throw "${leaf}: dayVersionFormat must be true or false." }
    if ($null -ne $json.selfContained -and $json.selfContained -isnot [bool]) { throw "${leaf}: selfContained must be true or false." }
    if ($json.selfContained -and $json.type -ne 'application') { throw "${leaf}: selfContained only applies to application." }
    if ($null -ne $json.runtime -and -not $json.selfContained) { throw "${leaf}: runtime only applies with selfContained true." }

    $fields = switch ($json.type) {
        'nuget'       { @{ Required = @('deployPath'); Optional = @() } }
        'application' { @{ Required = @('deployPath'); Optional = @('servers', 'user', 'logsPath', 'database') } }
        'service'     { @{ Required = @('servers', 'deployPath', 'logsPath', 'user', 'serviceName'); Optional = @('database') } }
        'iis'         { @{ Required = @('servers', 'deployPath', 'logsPath', 'user', 'siteName', 'appPoolName', 'healthUrl'); Optional = @('database') } }
    }
    $environments = [ordered]@{}
    foreach ($property in $json.environments.PSObject.Properties) {
        $name = $property.Name
        if ($knownEnvironments -notcontains $name) { throw "${leaf}: environment '$name' must be test, rec or prod." }
        $cfg = $property.Value
        $cfgNames = @($cfg.PSObject.Properties.Name)
        $unknown = @($cfgNames | Where-Object { $fields.Required -notcontains $_ -and $fields.Optional -notcontains $_ })
        if ($unknown.Count) { throw "${leaf}: environments.$name has unknown properties: $($unknown -join ', ')." }
        foreach ($required in $fields.Required) {
            $value = $cfg.$required
            $empty = if ($required -eq 'servers') { @($value | Where-Object { $_ }).Count -eq 0 } else { -not "$value".Trim() }
            if ($empty) { throw "${leaf}: environments.$name.$required is required." }
        }
        if ($json.type -eq 'iis' -and $cfg.healthUrl -notmatch '^https?://') { throw "${leaf}: environments.$name.healthUrl must be an http(s) URL." }
        # application: with servers it is delivered like a service (WinRM, folder on the server), otherwise copied
        # to a share.
        if ($json.type -eq 'application') {
            if (@($cfg.servers | Where-Object { $_ }).Count -gt 0) {
                if (-not "$($cfg.user)".Trim()) { throw "${leaf}: environments.$name.user is required when servers is set." }
                if ($cfg.deployPath -like '*{version}*') { throw "${leaf}: environments.$name.deployPath can't contain {version} when servers is set: the folder is replaced, with a backup." }
            }
            else {
                $serverOnly = @('user', 'logsPath' | Where-Object { $cfgNames -contains $_ })
                if ($serverOnly.Count) { throw "${leaf}: environments.$name.$($serverOnly -join ', ') only applies with servers." }
            }
        }
        if ($null -ne $cfg.database) {
            $dbNames = @($cfg.database.PSObject.Properties.Name)
            $unknown = @($dbNames | Where-Object { @('server', 'name', 'user') -notcontains $_ })
            if ($unknown.Count) { throw "${leaf}: environments.$name.database has unknown properties: $($unknown -join ', ')." }
            foreach ($required in 'server', 'name') {
                if (-not "$($cfg.database.$required)".Trim()) { throw "${leaf}: environments.$name.database.$required is required." }
            }
            # SqlClient takes a password only for SQL logins: a Windows account connects through the current identity.
            if ("$($cfg.database.user)" -match '\\') {
                throw "${leaf}: environments.$name.database.user '$($cfg.database.user)' is a Windows account: use a SQL login, or remove user and run the script as that account."
            }
        }
        $environments[$name] = $cfg
    }
    if ($environments.Count -eq 0) { throw "${leaf}: at least one environment is required." }

    $migrationsPath = if ($json.migrationsPath) { $json.migrationsPath } else { 'db/migrations' }
    $runtime = if ($json.runtime) { $json.runtime } else { 'win-x64' }
    [pscustomobject]@{
        Id               = [IO.Path]::GetFileNameWithoutExtension($file)
        Type             = $json.type
        TargetPath       = $json.targetPath
        DayVersionFormat = [bool]$json.dayVersionFormat
        SelfContained    = [bool]$json.selfContained
        Runtime          = $runtime
        MigrationsPath   = $migrationsPath
        Environments     = $environments
        Directory        = Split-Path $file
    }
}

$propertyGroupPattern = '(?s)<PropertyGroup\b[^>]*>.*?</PropertyGroup>'
$assemblyInfoPattern = '(?m)^\s*\[assembly:\s*Assembly(?:File)?Version\("([^"]+)"\)\]'

# Version source: a PropertyGroup of the csproj (never a PackageReference), else Properties\AssemblyInfo.cs.
function Get-ProjectInfo($settings) {
    $path = Join-Path $settings.Directory $settings.TargetPath
    if (-not (Test-Path $path -PathType Leaf)) { throw "Project not found: $path (targetPath)." }
    $path = (Resolve-Path $path).Path
    $text = Read-Latin1 $path

    $assemblyName = [regex]::Match($text, '<AssemblyName>\s*([^<]+?)\s*</AssemblyName>').Groups[1].Value
    if (-not $assemblyName) { $assemblyName = [IO.Path]::GetFileNameWithoutExtension($path) }

    $versionFile = $null
    $current = $null
    foreach ($name in 'Version', 'FileVersion', 'AssemblyVersion') {
        foreach ($group in [regex]::Matches($text, $propertyGroupPattern)) {
            $match = [regex]::Match($group.Value, "<$name>\s*([^<]+?)\s*</$name>")
            if ($match.Success -and -not $current) { $current = $match.Groups[1].Value; $versionFile = $path }
        }
    }
    if (-not $current) {
        $assemblyInfo = Join-Path (Split-Path $path) 'Properties\AssemblyInfo.cs'
        if (Test-Path $assemblyInfo) {
            $match = [regex]::Match((Read-Latin1 $assemblyInfo), $assemblyInfoPattern)
            if ($match.Success) { $current = $match.Groups[1].Value; $versionFile = $assemblyInfo }
        }
    }
    if (-not $current) { throw "No version in $(Split-Path $path -Leaf): add <Version>, <FileVersion> or <AssemblyVersion> to a PropertyGroup." }

    [pscustomobject]@{
        Path           = $path
        Directory      = Split-Path $path
        IsSdk          = ($text -match '<Project[^>]*\sSdk\s*=') -or ($text -match '<Sdk\s+Name\s*=')
        AssemblyName   = $assemblyName
        VersionFile    = $versionFile
        CurrentVersion = $current
    }
}

function Get-NextVersion([string] $current, [string] $change, [bool] $dayFormat) {
    if ($dayFormat) {
        # The date part is read with 3 or 4 digits (1.26.925.0 exists) and always written with 4.
        if ($current -notmatch '^(\d+)\.(\d{2})\.(\d{3,4})\.(\d+)$') {
            throw "Version '$current' does not match {major}.{yy}.{MMdd}.{minor} (dayVersionFormat true)."
        }
        $major = [int]$Matches[1]
        $year = Get-Date -Format 'yy'
        $day = Get-Date -Format 'MMdd'
        if ($change -eq 'major') { return "$($major + 1).$year.$day.0" }
        $counter = if ($Matches[2] -eq $year -and [int]$Matches[3] -eq [int]$day) { [int]$Matches[4] + 1 } else { 0 }
        return "$major.$year.$day.$counter"
    }
    if ($current -notmatch '^(\d+)\.(\d+)\.(\d+)(?:\.0)?$') {
        throw "Version '$current' does not match {major}.{minor}.{patch} (dayVersionFormat false)."
    }
    $major = [int]$Matches[1]; $minor = [int]$Matches[2]; $patch = [int]$Matches[3]
    switch ($change) {
        'major' { "$($major + 1).0.0" }
        'minor' { "$major.$($minor + 1).0" }
        'patch' { "$major.$minor.$($patch + 1)" }
    }
}

function Set-ProjectVersion($project, [string] $version) {
    $file = $project.VersionFile
    $text = Read-Latin1 $file
    if ($file -like '*.cs') {
        $text = $text -replace '(\[assembly:\s*Assembly(?:File|Informational)?Version\(")[^"]*("\))', "`${1}$version`${2}"
    }
    else {
        $text = [regex]::Replace($text, $propertyGroupPattern, [Text.RegularExpressions.MatchEvaluator] {
            param($group)
            $group.Value -replace '(<(Version|FileVersion|AssemblyVersion|PackageVersion)>)[^<]*(</\2>)', "`${1}$version`${3}"
        })
    }
    [IO.File]::WriteAllText($file, $text, $latin1)
}

# Environment config files next to the csproj. $null when there is nothing to stage (at most one config file).
function Get-ConfigLayout($settings, $project) {
    if ($settings.Type -eq 'nuget') { return $null }
    $base, $format = if ($settings.Type -eq 'application') { 'App.config', 'App.{0}.config' } else { 'appsettings.json', 'appsettings.{0}.json' }
    $files = @{}
    foreach ($name in $knownEnvironments) {
        $candidate = Join-Path $project.Directory ($format -f $name)
        if (Test-Path $candidate) { $files[$name] = $candidate }
    }
    $count = $files.Count + [int](Test-Path (Join-Path $project.Directory $base))
    if ($count -le 1) { return $null }
    [pscustomobject]@{ Files = $files; Format = $format }
}

# The file the application reads at run time: <assembly>.dll.config (.NET) or <assembly>.exe.config (.NET Framework).
function Get-ActiveConfigName($folder, $project) {
    $asm = $project.AssemblyName
    if (Test-Path (Join-Path $folder "$asm.dll.config")) { return "$asm.dll.config" }
    if (Test-Path (Join-Path $folder "$asm.exe.config")) { return "$asm.exe.config" }
    if (-not $project.IsSdk -and (Test-Path (Join-Path $folder "$asm.exe"))) { return "$asm.exe.config" }
    "$asm.dll.config"
}

# The binary whose version is checked. An IIS app is a dll, its exe being only a launcher.
function Get-MainBinary($folder, $project, $type) {
    $exe = Join-Path $folder "$($project.AssemblyName).exe"
    $dll = Join-Path $folder "$($project.AssemblyName).dll"
    if ($type -ne 'iis' -and (Test-Path $exe)) { return $exe }
    if (Test-Path $dll) { return $dll }
    if (Test-Path $exe) { return $exe }
    throw "Neither $($project.AssemblyName).dll nor .exe in $folder."
}

function Assert-Version([string] $file, [string] $expected) {
    $actual = (Get-Item $file).VersionInfo.FileVersion
    if (-not $actual -or (ConvertTo-ComparableVersion $actual) -ne (ConvertTo-ComparableVersion $expected)) {
        throw "Version of $(Split-Path $file -Leaf) is '$actual', expected '$expected'."
    }
}

function Get-Tags([string[]] $envNames, [string] $version) {
    $tags = [ordered]@{}
    foreach ($name in $envNames) { $tags[$name] = "$($settings.Id)/$name/v$version" }
    $tags
}

# --- Build -------------------------------------------------------------------------------------------------------

function Get-MSBuild {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) { throw 'Old-style project: Visual Studio (vswhere) is required for the build.' }
    $msbuild = & $vswhere -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
    if (-not $msbuild) { throw 'MSBuild not found.' }
    $msbuild
}

function Get-BuildTool($project) {
    if (-not $project.IsSdk) {
        if ($settings.SelfContained) { throw 'selfContained needs an SDK-style project (.NET, not .NET Framework).' }
        return Get-MSBuild
    }
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw '.NET SDK not found (dotnet).' }
    "dotnet $(& dotnet --version)"
}

function Invoke-Build($settings, $project, [string] $output, [string] $version) {
    if ($project.IsSdk) {
        $verb = switch ($settings.Type) { 'nuget' { 'pack' } 'application' { 'build' } default { 'publish' } }
        # Self-contained: the .NET runtime ships with the app, nothing to install on the machines running it.
        if ($settings.SelfContained) { $verb = 'publish' }
        # A private feed with expired credentials (401) must not block the restore.
        $arguments = @($verb, $project.Path, '-c', 'Release', '-o', $output, '--nologo', '-p:RestoreIgnoreFailedSources=true')
        if ($settings.Type -eq 'nuget') { $arguments += "-p:PackageVersion=$version" }
        if ($settings.SelfContained) { $arguments += @('--self-contained', 'true', '-r', $settings.Runtime) }
        if ($verb -eq 'publish' -and (Test-Path (Join-Path $project.Directory 'Properties\PublishProfiles\FolderProfile.pubxml'))) {
            $arguments += '-p:PublishProfile=FolderProfile'
        }
        & dotnet @arguments
        if ($LASTEXITCODE -ne 0) { throw "dotnet $verb failed (code $LASTEXITCODE)." }
        return
    }

    $msbuild = Get-MSBuild
    $arguments = @($project.Path, '/p:Configuration=Release', '/v:minimal', '/nologo')
    $arguments += switch ($settings.Type) {
        'nuget' { '/t:Rebuild,Pack', "/p:PackageOutputPath=$output", "/p:PackageVersion=$version" }
        default { '/t:Rebuild', "/p:OutDir=$output" }
    }
    & $msbuild @arguments
    if ($LASTEXITCODE -ne 0) { throw "MSBuild failed (code $LASTEXITCODE)." }
}

function Get-Package([string] $output) {
    $packages = @(Get-ChildItem $output -Filter '*.nupkg' -File | Where-Object Name -notlike '*.symbols.nupkg')
    if ($packages.Count -ne 1) { throw "Expected one .nupkg in $output, found $($packages.Count)." }
    $packages[0].FullName
}

# --- Local delivery ----------------------------------------------------------------------------------------------

function Resolve-LocalTarget($cfg, [string] $version) { $cfg.deployPath.Replace('{version}', $version) }

# Refusals of a local delivery that can be known before building.
function Test-LocalTarget($settings, $cfg, [string] $target) {
    if ($settings.Type -eq 'nuget') {
        if ($target -notmatch '^https?://' -and -not (Test-Path $target -PathType Container)) { throw "feed folder not found: $target" }
        return
    }
    if ($cfg.deployPath -like '*{version}*') {
        if ((Test-Path $target) -and -not $isOverwrite) { throw "$target already exists. Bump the version, or rerun with -Change overwrite." }
        $parent = Split-Path $target
        if (-not (Test-Path $parent -PathType Container)) { throw "parent folder not found: $parent" }
        return
    }
    # A folder without {version} is shared (plugins folder, ...): it must already exist.
    if (-not (Test-Path $target -PathType Container)) { throw "target folder not found: $target" }
}

function Publish-Local($settings, $project, $cfg, [string] $source, [string] $version, [string] $target) {
    if ($settings.Type -eq 'nuget') {
        if ($target -match '^https?://') {
            & dotnet nuget push $source --source $target
            if ($LASTEXITCODE -ne 0) { throw "dotnet nuget push failed (code $LASTEXITCODE)." }
            return "pushed to $target"
        }
        $destination = Join-Path $target (Split-Path $source -Leaf)
        if ((Test-Path $destination) -and -not $isOverwrite) { throw "$destination already exists. Rerun with -Change overwrite." }
        Copy-Item $source $destination -Force
        return "copied to $destination"
    }

    if ($cfg.deployPath -like '*{version}*') {
        if (Test-Path $target) {
            if (-not $isOverwrite) { throw "$target already exists. Rerun with -Change overwrite." }
            Remove-Item $target -Recurse -Force
        }
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Copy-Item (Join-Path $source '*') $target -Recurse -Force
        return "copied to $target"
    }

    # Shared folder: files are copied over, nothing is deleted (other projects may live there).
    $mainName = Split-Path (Get-MainBinary $source $project $settings.Type) -Leaf
    $deployed = Join-Path $target $mainName
    if ((Test-Path $deployed) -and -not $isOverwrite -and
        (ConvertTo-ComparableVersion (Get-Item $deployed).VersionInfo.FileVersion) -eq (ConvertTo-ComparableVersion $version)) {
        throw "$deployed is already $version. Rerun with -Change overwrite."
    }
    Copy-Item (Join-Path $source '*') $target -Recurse -Force
    try { Assert-Version $deployed $version } catch { throw "After the copy: $($_.Exception.Message) A file may be locked." }
    "copied to $target"
}

# --- Database migrations -----------------------------------------------------------------------------------------

$journalTable = 'dbo.MigrationJournal'
$migrationNamePattern = '^\d{8}_\d{4}_[^\\/]+\.sql$'
# GO is a batch separator of the SQL tools, not T-SQL: the script is split on it.
$goPattern = '(?im)^[ \t]*GO[ \t]*;?[ \t]*\r?$'

function Get-Migrations($settings) {
    $folder = Join-Path $settings.Directory $settings.MigrationsPath
    if (-not (Test-Path $folder -PathType Container)) { throw "Migrations folder not found: $folder (migrationsPath)." }
    $files = @(Get-ChildItem $folder -Filter '*.sql' -File | Sort-Object Name)
    $badNames = @($files | Where-Object Name -notmatch $migrationNamePattern)
    if ($badNames.Count) { throw "Migration names must be yyyymmdd_hhmm_name.sql: $($badNames.Name -join ', ')." }
    $files
}

function Open-Database($db, $credential) {
    $builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $builder['Data Source'] = $db.server
    $builder['Initial Catalog'] = $db.name
    $builder['Application Name'] = 'Deployeur'
    $builder['Connect Timeout'] = 15
    if (-not $credential) { $builder['Integrated Security'] = $true }
    $connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString
    if ($credential) {
        # SqlCredential keeps the password out of the connection string.
        $password = $credential.Password.Copy()
        $password.MakeReadOnly()
        $connection.Credential = New-Object System.Data.SqlClient.SqlCredential($credential.UserName, $password)
    }
    $connection.Open()
    $connection
}

function Invoke-Sql($connection, [string] $sql, $transaction = $null, [hashtable] $parameters = @{}) {
    $sqlCommand = $connection.CreateCommand()
    try {
        $sqlCommand.CommandText = $sql
        $sqlCommand.CommandTimeout = 0
        $sqlCommand.Transaction = $transaction
        foreach ($key in $parameters.Keys) { [void]$sqlCommand.Parameters.AddWithValue("@$key", $parameters[$key]) }
        [void]$sqlCommand.ExecuteNonQuery()
    }
    finally { $sqlCommand.Dispose() }
}

# Names of the applied scripts. Empty when the journal does not exist yet (nothing migrated).
function Get-AppliedMigrations($connection) {
    $sqlCommand = $connection.CreateCommand()
    try {
        $sqlCommand.CommandText = "IF OBJECT_ID(N'$journalTable', N'U') IS NOT NULL SELECT ScriptName FROM $journalTable"
        $reader = $sqlCommand.ExecuteReader()
        try { while ($reader.Read()) { $reader.GetString(0) } }
        finally { $reader.Dispose() }
    }
    finally { $sqlCommand.Dispose() }
}

function Invoke-Migrations($db, $credential, [object[]] $files) {
    $connection = Open-Database $db $credential
    try {
        Invoke-Sql $connection "IF OBJECT_ID(N'$journalTable', N'U') IS NULL CREATE TABLE $journalTable (ScriptName nvarchar(255) NOT NULL PRIMARY KEY, AppliedAt datetime2 NOT NULL DEFAULT SYSUTCDATETIME())"
        $applied = @(Get-AppliedMigrations $connection)
        $pending = @($files | Where-Object { $applied -notcontains $_.Name })
        if ($pending.Count -eq 0) { Write-Host "Database $($db.name): up to date."; return }

        foreach ($file in $pending) {
            Write-Host "  $($file.Name)"
            $batches = @([regex]::Split([IO.File]::ReadAllText($file.FullName), $goPattern) | Where-Object { $_.Trim() })
            $transaction = $connection.BeginTransaction()
            try {
                foreach ($batch in $batches) { Invoke-Sql $connection $batch $transaction }
                Invoke-Sql $connection "INSERT INTO $journalTable (ScriptName) VALUES (@name)" $transaction @{ name = $file.Name }
                $transaction.Commit()
            }
            catch {
                # A severe error may already have rolled back the transaction.
                try { $transaction.Rollback() } catch { }
                throw [Exception]::new("Migration $($file.Name) failed, rolled back: $($_.Exception.Message)", $_.Exception)
            }
        }
        Write-Host "Database $($db.name): $($pending.Count) migration(s) applied." -ForegroundColor Green
    }
    finally { $connection.Dispose() }
}

# --- Credentials -------------------------------------------------------------------------------------------------

# Asked once, up front. One prompt per account for the whole run: environments and .deploy files sharing an account
# share the answer.
$script:remoteCredentials = @{}
$script:databaseCredentials = @{}

function Get-RemoteCredentials([string[]] $envNames) {
    $byEnvironment = @{}
    if ($CurrentIdentity) { return $byEnvironment }
    foreach ($name in $envNames) {
        if (-not (Test-RemoteEnvironment $settings.Environments[$name])) { continue }
        if ($Credential) { $byEnvironment[$name] = $Credential; continue }
        $user = $settings.Environments[$name].user
        if (-not $script:remoteCredentials.ContainsKey($user)) {
            $answer = Get-Credential -UserName $user -Message "Deployment account for $($name.ToUpper())"
            if (-not $answer) { throw [OperationCanceledException]::new('Cancelled: no credential given.') }
            $script:remoteCredentials[$user] = $answer
        }
        $byEnvironment[$name] = $script:remoteCredentials[$user]
    }
    $byEnvironment
}

# Keyed by server and login: the same login name on two servers may have two passwords.
function Get-DatabaseCredentials([string[]] $envNames) {
    $byEnvironment = @{}
    foreach ($name in $envNames) {
        $db = $settings.Environments[$name].database
        if (-not $db -or -not $db.user) { continue }
        $key = "$($db.server)|$($db.user)"
        if (-not $script:databaseCredentials.ContainsKey($key)) {
            $answer = Get-Credential -UserName $db.user -Message "SQL account for $($name.ToUpper()) ($($db.server)/$($db.name))"
            if (-not $answer) { throw [OperationCanceledException]::new('Cancelled: no credential given.') }
            $script:databaseCredentials[$key] = $answer
        }
        $byEnvironment[$name] = $script:databaseCredentials[$key]
    }
    $byEnvironment
}

# --- Checks: collected, so that doctor reports every problem at once ---------------------------------------------

$script:checks = New-Object System.Collections.Generic.List[object]
$script:quietChecks = $false

function Add-CheckResult([string] $scope, [string] $name, [string] $status, [string] $detail) {
    $script:checks.Add([pscustomobject]@{ Scope = $scope; Name = $name; Status = $status; Detail = $detail })
    if ($status -eq 'ok' -and $script:quietChecks) { return }
    $color = @{ ok = 'Green'; warn = 'Yellow'; fail = 'Red' }[$status]
    Write-Host ('  [{0,-4}] {1,-20} {2,-16} {3}' -f $status.ToUpper(), $scope, $name, $detail) -ForegroundColor $color
}

function New-CheckWarning([string] $text) { [pscustomobject]@{ CheckWarning = $text } }

function Get-LastCheck { $script:checks[$script:checks.Count - 1] }

# The body returns the detail (ok), a New-CheckWarning (warn), or throws (fail). Parameter names are unusual on
# purpose: the body reads its variables ($cfg, $envName...) from the caller through PowerShell's dynamic scoping.
function Invoke-Check([string] $CheckScope, [string] $CheckName, [scriptblock] $CheckBody) {
    try {
        $checkOutcome = @(& $CheckBody) | Select-Object -Last 1
        if ($checkOutcome.CheckWarning) { Add-CheckResult $CheckScope $CheckName 'warn' $checkOutcome.CheckWarning }
        else { Add-CheckResult $CheckScope $CheckName 'ok' "$checkOutcome" }
    }
    catch {
        # .NET method calls wrap the real error ("Exception calling Open with 0 arguments: ...").
        $checkError = $_.Exception
        if ($checkError -is [System.Management.Automation.MethodInvocationException] -and $checkError.InnerException) { $checkError = $checkError.InnerException }
        Add-CheckResult $CheckScope $CheckName 'fail' $checkError.Message
    }
}

# Everything that can be refused without touching a server or a database.
function Invoke-LocalChecks([string[]] $envNames, [string] $version, $layout, $tags, [bool] $createTags) {
    Invoke-Check 'all' 'Build tool' { Get-BuildTool $project }
    if (-not $isOverwrite) {
        Invoke-Check 'all' 'Git repository' {
            if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git not found.' }
            if (-not (Invoke-Git @('rev-parse', '--is-inside-work-tree')).Ok) { throw "$($settings.Directory) is not in a git repository: the bump can't be committed." }
            $settings.Directory
        }
        if ((Get-LastCheck).Status -ne 'fail') {
            $versionLeaf = Split-Path $project.VersionFile -Leaf
            Invoke-Check 'all' 'Version file' {
                if ((Invoke-Git @('status', '--porcelain', '--', $project.VersionFile)).Output) {
                    throw "$versionLeaf has uncommitted changes: commit or stash them, it is committed with the bump."
                }
                "$versionLeaf clean"
            }
            Invoke-Check 'all' 'Working tree' {
                if ((Invoke-Git @('status', '--porcelain', '--untracked-files=no')).Output) {
                    return New-CheckWarning 'uncommitted changes: they are built, but only the bump is committed.'
                }
                'clean'
            }
        }
    }
    foreach ($envName in $envNames) {
        $cfg = $settings.Environments[$envName]
        if ($layout) {
            Invoke-Check $envName 'Config file' {
                $file = $layout.Files[$envName]
                if (-not $file) { throw "$($layout.Format -f $envName) not found next to $(Split-Path $project.Path -Leaf)." }
                Split-Path $file -Leaf
            }
        }
        if ($cfg.servers) {
            Invoke-Check $envName 'Servers' {
                $targets = @(Get-TargetServers $cfg)
                if ($targets.Count -eq 0) { throw "none of $($Server -join ', ') is a server of this environment ($($cfg.servers -join ', '))." }
                $targets -join ', '
            }
        }
        if (-not (Test-RemoteEnvironment $cfg)) {
            $target = Resolve-LocalTarget $cfg $version
            Invoke-Check $envName 'Target' { Test-LocalTarget $settings $cfg $target; $target }
        }
        if ($createTags) {
            Invoke-Check $envName 'Tag' {
                if ((Invoke-Git @('rev-parse', '-q', '--verify', "refs/tags/$($tags[$envName])")).Ok) { throw "$($tags[$envName]) already exists: this version was already deployed." }
                "$($tags[$envName]) free"
            }
        }
        if ($cfg.database) {
            Invoke-Check $envName 'Migrations' { "$(@(Get-Migrations $settings).Count) script(s) in $($settings.MigrationsPath)" }
        }
    }
}

function Assert-Checks {
    $failed = @($script:checks | Where-Object Status -eq 'fail')
    if ($failed.Count) { throw "$($failed.Count) check(s) failed, nothing changed. Run doctor for the full report." }
}

# --- Remote (runs on each server) --------------------------------------------------------------------------------

function Get-TargetServers($cfg) {
    @($cfg.servers | Where-Object { -not $Server -or $Server -contains $_ })
}

# service and iis always; application when it lists servers (otherwise it is copied to a share).
function Test-RemoteEnvironment($cfg) {
    # Not @($cfg.servers).Count: @($null) has one element.
    (@('service', 'iis') -contains $settings.Type) -or ($settings.Type -eq 'application' -and @($cfg.servers | Where-Object { $_ }).Count -gt 0)
}

function New-RemoteSession([string] $computer, $credential) {
    $connection = @{ ComputerName = $computer }
    if ($credential) { $connection.Credential = $credential }
    New-PSSession @connection
}

function Get-RemoteStepsText {
    if ($settings.Type -eq 'application') { return 'check processes, backup, replace' }
    'stop, backup, replace, start'
}

# First arguments of $remoteDeploy and $remoteDoctor.
function Get-RemoteArguments($cfg) {
    @($settings.Type, $cfg.deployPath, $cfg.logsPath, $cfg.serviceName, $cfg.siteName, $cfg.appPoolName, $cfg.healthUrl, $project.AssemblyName)
}

# Deploy and restore share the same steps. Deploy: $archive is the package sent to a temp folder. Restore: $archive
# is the file name of a backup in bak\. Said explicitly: comparing paths fails on 8.3 names (NICOLA~1), and a restore
# taken for a deploy would delete bak\ as the package's temp folder.
$remoteDeploy = {
    param($type, $root, $logsPath, $serviceName, $siteName, $appPoolName, $healthUrl, $assemblyName, $archive, $isRestore, $backupsToKeep, $killBlocking)
    $ErrorActionPreference = 'Stop'
    $root = $root.TrimEnd('\')
    $bak = Join-Path $root 'bak'
    $archiveName = Split-Path $archive -Leaf
    if ($isRestore) { $archive = Join-Path $bak $archiveName }
    $7z = 'C:\Program Files\7-Zip\7z.exe'
    $hint = "Backup of the previous version: $bak."
    if ($logsPath) { $hint = "Logs: $logsPath. $hint" }

    # application: nothing to start, the files are only replaced.
    function Start-Target {
        if ($type -eq 'iis') { Start-WebAppPool -Name $appPoolName; Start-Website -Name $siteName }
        elseif ($type -eq 'service') { Start-Service -Name $serviceName }
    }
    # A process just stopped can take a few seconds to exit: give it 15 s.
    function Get-BlockingProcesses {
        $deadline = (Get-Date).AddSeconds(15)
        while ($true) {
            $found = @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) })
            if ($found.Count -eq 0 -or (Get-Date) -gt $deadline) { return $found }
            Start-Sleep -Seconds 1
        }
    }
    function Get-RecentErrors {
        $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 2; StartTime = (Get-Date).AddMinutes(-3) } -MaxEvents 5 -ErrorAction SilentlyContinue |
            ForEach-Object { "  [$($_.ProviderName)] " + ((($_.Message -split "`n") | Select-Object -First 3) -join ' ') }
        if ($events) { "Application event log (last 3 minutes):`n$($events -join "`n")" } else { 'No error in the Application event log (last 3 minutes).' }
    }

    # 2. Stop. The target must use this folder, otherwise files nobody runs would be replaced.
    if ($type -eq 'iis') {
        Import-Module WebAdministration
        $site = Get-Website | Where-Object Name -eq $siteName
        if (-not $site) { throw "IIS site '$siteName' not found. Nothing changed." }
        $sitePath = [Environment]::ExpandEnvironmentVariables($site.physicalPath).TrimEnd('\')
        if ($sitePath -ine $root) { throw "IIS site '$siteName' points to '$sitePath', not '$root'. Nothing changed." }
        if (-not (Test-Path "IIS:\AppPools\$appPoolName")) { throw "Application pool '$appPoolName' not found. Nothing changed." }
        $binary = Join-Path $root "$assemblyName.dll"
        if ($site.State -ne 'Stopped') { Stop-Website -Name $siteName }
        if ((Get-WebAppPoolState -Name $appPoolName).Value -ne 'Stopped') { Stop-WebAppPool -Name $appPoolName }
        $deadline = (Get-Date).AddSeconds(90)
        while ((Get-WebAppPoolState -Name $appPoolName).Value -ne 'Stopped') {
            if ((Get-Date) -gt $deadline) { Start-Website -Name $siteName; throw "Pool '$appPoolName' did not stop within 90 s. Nothing changed." }
            Start-Sleep -Seconds 1
        }
    }
    elseif ($type -eq 'application') {
        # Nothing to stop: the app must not be running from the folder. The folder is created on the first deploy.
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $binary = Join-Path $root "$assemblyName.exe"
        if (-not (Test-Path $binary)) { $binary = Join-Path $root "$assemblyName.dll" }
        $blocking = @(Get-BlockingProcesses)
        if ($blocking.Count -gt 0) {
            $names = ($blocking | ForEach-Object { "$($_.Name) ($($_.Id))" }) -join ', '
            if (-not $killBlocking) { throw "Running from '$root': $names. Nothing changed. Close them, or rerun with -KillBlocking." }
            $blocking | Stop-Process -Force
            Start-Sleep -Seconds 2
        }
    }
    else {
        $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
        if (-not $definition) { throw "Service '$serviceName' not found. Nothing changed." }
        $binary = if ($definition.PathName -match '^\s*"?([^"]+?\.exe)') { $Matches[1] } else { $definition.PathName }
        if (-not $binary.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Service '$serviceName' runs '$binary', outside '$root'. Nothing changed: fix deployPath or the service (sc config)."
        }
        $service = Get-Service -Name $serviceName
        if ($service.Status -ne 'Stopped') {
            Stop-Service -Name $serviceName -Force
            try { $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(90)) }
            catch { throw "Service '$serviceName' did not stop within 90 s. Nothing changed." }
        }
        # The service can report Stopped while its process, or its children, still exit.
        $blocking = @(Get-BlockingProcesses)
        if ($blocking.Count -gt 0) {
            $names = ($blocking | ForEach-Object { "$($_.Name) ($($_.Id))" }) -join ', '
            if (-not $killBlocking) {
                Start-Service -Name $serviceName
                throw "Still running from '$root': $names. Service restarted, nothing changed. Wait for them, or rerun with -KillBlocking."
            }
            $blocking | Stop-Process -Force
            Start-Sleep -Seconds 2
        }
    }

    # 3. Back up the whole folder, bak excluded. The version in the name is what the restore menu shows.
    #    Only the backups made by this script rotate, and never the one being restored.
    try {
        $content = @(Get-ChildItem $root -Force -ErrorAction SilentlyContinue | Where-Object Name -ne 'bak')
        if ($content.Count -gt 0) {
            New-Item -ItemType Directory -Path $bak -Force | Out-Null
            $name = 'backup_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
            if (Test-Path $binary) {
                $running = (Get-Item $binary).VersionInfo.FileVersion
                if ($running) { $name += "_v$running" }
            }
            if (Test-Path $7z) {
                & $7z a -t7z -mx=3 '-x!bak' (Join-Path $bak "$name.7z") (Join-Path $root '*') | Out-Null
                if ($LASTEXITCODE -gt 1) { throw "7-Zip failed (code $LASTEXITCODE)." }
            }
            else {
                # Not Compress-Archive: its module does not load on every server.
                Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
                $prefixBak = "$bak\"
                $zipArchive = [IO.Compression.ZipFile]::Open((Join-Path $bak "$name.zip"), 'Create')
                try {
                    Get-ChildItem $root -Recurse -File -Force |
                        Where-Object { -not $_.FullName.StartsWith($prefixBak, [StringComparison]::OrdinalIgnoreCase) } |
                        ForEach-Object {
                            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zipArchive, $_.FullName, $_.FullName.Substring($root.Length + 1).Replace('\', '/'), 'Optimal')
                        }
                }
                finally { $zipArchive.Dispose() }
            }
            Get-ChildItem $bak -File -Filter 'backup_*' | Where-Object { -not $isRestore -or $_.Name -ne $archiveName } |
                Sort-Object LastWriteTime -Descending | Select-Object -Skip $backupsToKeep | Remove-Item -Force
        }
    }
    catch {
        Start-Target
        $restarted = if ($type -eq 'application') { '' } else { 'Restarted, ' }
        throw "Backup failed: $($_.Exception.Message) ${restarted}nothing changed."
    }

    # 4. Remove the old files. bak stays. The machine override (appsettings.<machine>.json) stays on a deploy, the
    #    package never contains it; a restore removes it too, the backup holds its copy.
    $keep = @('bak')
    if (-not $isRestore) { $keep += "appsettings.$env:COMPUTERNAME.json" }
    try {
        Get-ChildItem $root -Force | Where-Object { $keep -notcontains $_.Name } | Remove-Item -Recurse -Force
        # 5. Uncompress the archive.
        if ($archive -like '*.7z') {
            if (-not (Test-Path $7z)) { throw "7-Zip is required to uncompress $(Split-Path $archive -Leaf)." }
            & $7z x -y "-o$root" $archive | Out-Null
            if ($LASTEXITCODE -gt 1) { throw "7-Zip failed (code $LASTEXITCODE)." }
        }
        else {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [IO.Compression.ZipFile]::ExtractToDirectory($archive, $root)
        }
    }
    catch { throw "Replacing the files failed: $($_.Exception.Message) $hint" }
    # Only the temp folder made for the package (deploy_<guid>), never anything else.
    $packageFolder = Split-Path $archive
    if (-not $isRestore -and (Split-Path $packageFolder -Leaf) -like 'deploy_*') { Remove-Item $packageFolder -Recurse -Force }

    # 6. Start and verify.
    if ($type -eq 'application') { return "files replaced in $root" }
    if ($type -eq 'iis') {
        try { Start-Target } catch { throw "Could not start site '$siteName': $($_.Exception.Message) $hint" }
        # A pool starts on the first request: the probe triggers it and proves the site answers.
        $ok = $false
        for ($try = 1; $try -le 10 -and -not $ok; $try++) {
            try { $ok = (Invoke-RestMethod -Uri $healthUrl -TimeoutSec 15 -UseBasicParsing).etat -eq 'ok' } catch { }
            if (-not $ok) { Start-Sleep -Seconds 3 }
        }
        if (-not $ok) { throw "No 'etat = ok' from $healthUrl after 10 tries. $hint" }
        return "site '$siteName' started, $healthUrl ok"
    }

    try { Start-Target } catch { throw "Could not start '$serviceName': $($_.Exception.Message)`n$(Get-RecentErrors)`n$hint" }
    try { (Get-Service -Name $serviceName).WaitForStatus('Running', [TimeSpan]::FromSeconds(60)) } catch { }
    Start-Sleep -Seconds 10   # a service that crashes at startup goes through Running briefly
    $status = (Get-Service -Name $serviceName).Status
    if ($status -ne 'Running') { throw "Service '$serviceName' is $status 10 s after its start.`n$(Get-RecentErrors)`n$hint" }
    "service '$serviceName' running"
}

# Read-only: what deploy and restore need on the server.
$remoteDoctor = {
    param($type, $root, $logsPath, $serviceName, $siteName, $appPoolName, $healthUrl, $assemblyName)
    $ErrorActionPreference = 'Stop'
    $root = $root.TrimEnd('\')
    $binary = $null
    function Out-Check([string] $name, [string] $status, [string] $detail) { [pscustomobject]@{ Name = $name; Status = $status; Detail = $detail } }

    if (Test-Path $root -PathType Container) { Out-Check 'Deploy folder' 'ok' $root }
    elseif ($type -eq 'application') { Out-Check 'Deploy folder' 'warn' "$root not found: created on the first deploy" }
    else { Out-Check 'Deploy folder' 'fail' "$root not found" }
    if ($logsPath) {
        if (Test-Path $logsPath -PathType Container) { Out-Check 'Logs folder' 'ok' $logsPath } else { Out-Check 'Logs folder' 'warn' "$logsPath not found" }
    }

    $backups = @(Get-ChildItem (Join-Path $root 'bak') -File -Filter 'backup_*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($backups.Count) { Out-Check 'Backups' 'ok' "$($backups.Count), latest $($backups[0].Name)" }
    else { Out-Check 'Backups' 'warn' 'none: nothing to restore before the next deploy' }
    if (Test-Path 'C:\Program Files\7-Zip\7z.exe') { Out-Check '7-Zip' 'ok' 'found' }
    else { Out-Check '7-Zip' 'warn' 'not found: backups use .NET zip (slower, bigger)' }

    if ($type -eq 'application') {
        $running = @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) })
        if ($running.Count) { Out-Check 'Processes' 'warn' "running from the folder, a deploy refuses unless -KillBlocking: $(($running | ForEach-Object { "$($_.Name) ($($_.Id))" }) -join ', ')" }
        else { Out-Check 'Processes' 'ok' 'none running from the folder' }
        $binary = Join-Path $root "$assemblyName.exe"
        if (-not (Test-Path $binary)) { $binary = Join-Path $root "$assemblyName.dll" }
    }

    $drive = Split-Path $root -Qualifier
    $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$drive'"
    if ($disk) {
        $freeGb = [math]::Round($disk.FreeSpace / 1GB, 1)
        $status = if ($freeGb -lt 2) { 'warn' } else { 'ok' }
        Out-Check 'Free space' $status "$freeGb GB on $drive"
    }

    if ($type -eq 'iis') {
        try { Import-Module WebAdministration } catch { Out-Check 'IIS' 'fail' "WebAdministration: $($_.Exception.Message)"; return }
        $site = Get-Website | Where-Object Name -eq $siteName
        if (-not $site) { Out-Check 'Site' 'fail' "'$siteName' not found" }
        else {
            $sitePath = [Environment]::ExpandEnvironmentVariables($site.physicalPath).TrimEnd('\')
            if ($sitePath -ine $root) { Out-Check 'Site' 'fail' "'$siteName' points to '$sitePath', not '$root'" }
            else { Out-Check 'Site' 'ok' "$siteName ($($site.State))" }
        }
        if (Test-Path "IIS:\AppPools\$appPoolName") { Out-Check 'Pool' 'ok' "$appPoolName ($((Get-WebAppPoolState -Name $appPoolName).Value))" }
        else { Out-Check 'Pool' 'fail' "'$appPoolName' not found" }
        try { $etat = (Invoke-RestMethod -Uri $healthUrl -TimeoutSec 15 -UseBasicParsing).etat } catch { $etat = $_.Exception.Message }
        if ($etat -eq 'ok') { Out-Check 'Health' 'ok' "$healthUrl etat = ok" } else { Out-Check 'Health' 'warn' "${healthUrl}: $etat" }
        $binary = Join-Path $root "$assemblyName.dll"
    }
    elseif ($type -eq 'service') {
        $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
        if (-not $definition) { Out-Check 'Service' 'fail' "'$serviceName' not found" }
        else {
            $binary = if ($definition.PathName -match '^\s*"?([^"]+?\.exe)') { $Matches[1] } else { $definition.PathName }
            if (-not $binary.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) { Out-Check 'Service' 'fail' "'$serviceName' runs '$binary', outside '$root'" }
            else { Out-Check 'Service' 'ok' "$serviceName ($($definition.State), as $($definition.StartName))" }
        }
    }
    if ($binary -and (Test-Path $binary)) { Out-Check 'Running version' 'ok' (Get-Item $binary).VersionInfo.FileVersion }
}

$remoteBackups = {
    param($root)
    Get-ChildItem (Join-Path $root.TrimEnd('\') 'bak') -File -Filter 'backup_*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; FullName = $_.FullName; SizeMB = [math]::Round($_.Length / 1MB, 1); Date = $_.LastWriteTime } }
}

function Publish-Remote([string] $envName, $cfg, [string] $package, $credential) {
    $zip = Join-Path $script:work "$envName.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($package, $zip, 'Optimal', $false)
    # One server after the other, stop at the first failure: the next ones keep running the previous version.
    foreach ($target in (Get-TargetServers $cfg)) {
        Write-Host "[$envName/$target] sending the package..."
        $session = New-RemoteSession $target $credential
        try {
            $remoteZip = Invoke-Command -Session $session -ScriptBlock {
                $folder = Join-Path ([IO.Path]::GetTempPath()) ('deploy_' + [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $folder | Out-Null
                Join-Path $folder 'package.zip'
            }
            Copy-Item $zip -Destination $remoteZip -ToSession $session
            Write-Host "[$envName/$target] $(Get-RemoteStepsText)..."
            $arguments = (Get-RemoteArguments $cfg) + @($remoteZip, $false, $backupsToKeep, [bool]$KillBlocking)
            $result = Invoke-Command -Session $session -ScriptBlock $remoteDeploy -ArgumentList $arguments
            Write-Host "[$envName/$target] OK: $result" -ForegroundColor Green
        }
        finally { Remove-PSSession $session }
    }
}

function Get-BackupVersion([string] $name) {
    if ($name -match '_v([\d.]+)\.(7z|zip)$') { return $Matches[1] }
    '?'
}

# --- Commands ----------------------------------------------------------------------------------------------------

function Write-Plan([string[]] $envNames, [string] $version, $layout, $tags, [bool] $createTags) {
    $account = if ($Credential) { $Credential.UserName } elseif ($CurrentIdentity) { "$env:USERDOMAIN\$env:USERNAME (current identity)" } else { $null }
    Write-Host "`nDeploy $($settings.Id) ($($settings.Type)) -> $(($envNames | ForEach-Object { $_.ToUpper() }) -join ', ')" -ForegroundColor Cyan
    Write-Host "  Project  : $($project.Path)"
    if ($isOverwrite) { Write-Host "  Version  : $version (overwrite: no bump, no commit, no tag)" }
    else { Write-Host "  Version  : $($project.CurrentVersion) -> $version ($Change, in $(Split-Path $project.VersionFile -Leaf))" }
    if ($settings.SelfContained) { Write-Host "  Build    : self-contained, $($settings.Runtime)" }
    Write-Host "  Config   : $(if ($layout) { $layout.Format -f '<env>' } else { 'none staged' })"
    foreach ($name in $envNames) {
        $cfg = $settings.Environments[$name]
        if (Test-RemoteEnvironment $cfg) {
            $what = switch ($settings.Type) {
                'iis'         { "site $($cfg.siteName), pool $($cfg.appPoolName), $($cfg.healthUrl)" }
                'service'     { "service $($cfg.serviceName)" }
                'application' { 'files only, nothing started' }
            }
            $user = if ($account) { $account } else { $cfg.user }
            Write-Host "  $($name.PadRight(9)): $((Get-TargetServers $cfg) -join ', ') - $($cfg.deployPath) - $what - as $user"
        }
        else { Write-Host "  $($name.PadRight(9)): $(Resolve-LocalTarget $cfg $version)" }
        if ($cfg.database) { Write-Host "  $(' ' * 9)  database $($cfg.database.server)/$($cfg.database.name), migrations from $($settings.MigrationsPath)" }
    }
    Write-Host "  Tags     : $(if ($createTags) { $tags.Values -join ', ' } else { 'none' })"
}

function Invoke-Deploy {
    $version = if ($isOverwrite) { $project.CurrentVersion } else { Get-NextVersion $project.CurrentVersion $Change $settings.DayVersionFormat }
    $layout = Get-ConfigLayout $settings $project
    $tags = Get-Tags $environments $version
    $createTags = -not $isOverwrite -and -not $NoTag

    Write-Plan $environments $version $layout $tags $createTags
    $script:quietChecks = $true
    Invoke-LocalChecks $environments $version $layout $tags $createTags
    Assert-Checks
    $migrations = @()
    if (@($environments | Where-Object { $settings.Environments[$_].database }).Count) { $migrations = @(Get-Migrations $settings) }

    $credentials = Get-RemoteCredentials $environments
    $dbCredentials = Get-DatabaseCredentials $environments
    Confirm-Production $environments

    $script:work = Join-Path ([IO.Path]::GetTempPath()) ("deploy_{0}_{1}" -f $settings.Id, (Get-Date -Format 'yyyyMMddHHmmss'))
    New-Item -ItemType Directory -Path $script:work | Out-Null
    $originalVersionFile = $null
    $delivered = @()
    $failure = $null
    try {
        # 1. Bump
        if (-not $isOverwrite) {
            $originalVersionFile = [IO.File]::ReadAllBytes($project.VersionFile)
            Set-ProjectVersion $project $version
            Write-Host "`nVersion: $($project.CurrentVersion) -> $version" -ForegroundColor Cyan
        }

        # 2. Build
        Write-Step "Build $(Split-Path $project.Path -Leaf) (Release)"
        $build = Join-Path $script:work 'build'
        Invoke-Build $settings $project $build $version
        if ($settings.Type -eq 'nuget') { $package = Get-Package $build }
        else { Assert-Version (Get-MainBinary $build $project $settings.Type) $version }

        # 3-4. Stage, migrate and deliver, environment by environment.
        foreach ($name in $environments) {
            Write-Step "Deliver $($settings.Id) $version -> $($name.ToUpper())"
            try {
                $cfg = $settings.Environments[$name]
                $source = if ($settings.Type -eq 'nuget') { $package } else { $build }
                if ($layout) {
                    $source = Join-Path $script:work "stage_$name"
                    Copy-Item $build $source -Recurse
                    # Only the target environment's config ships: no other environment, no machine override.
                    if ($settings.Type -eq 'application') {
                        Get-ChildItem $source -File | Where-Object { $_.Name -ieq 'App.config' -or $_.Name -match '^App\.(test|rec|prod)\.config$' } | Remove-Item -Force
                        $active = Get-ActiveConfigName $source $project
                    }
                    else {
                        Get-ChildItem $source -File -Filter 'appsettings.*.json' | Remove-Item -Force
                        $active = 'appsettings.json'
                    }
                    Copy-Item $layout.Files[$name] (Join-Path $source $active) -Force
                    Write-Host "$(Split-Path $layout.Files[$name] -Leaf) -> $active"
                    Assert-Version (Get-MainBinary $source $project $settings.Type) $version
                }
                # Before delivery: the new version may need the new schema, the old one keeps working with it.
                if ($cfg.database) { Invoke-Migrations $cfg.database $dbCredentials[$name] $migrations }
                if (Test-RemoteEnvironment $cfg) { Publish-Remote $name $cfg $source $credentials[$name] }
                else {
                    $target = Resolve-LocalTarget $cfg $version
                    Write-Host "OK: $(Publish-Local $settings $project $cfg $source $version $target)" -ForegroundColor Green
                }
                $delivered += $name
            }
            catch { $failure = $_; break }
        }
    }
    catch { $failure = $_ }

    # 5. Commit the bump if something shipped, otherwise undo it: the next run starts from the same version.
    $committed = $false
    if ($originalVersionFile) {
        if ($delivered.Count -eq 0) {
            [IO.File]::WriteAllBytes($project.VersionFile, $originalVersionFile)
            Write-Host "`nNothing delivered: $(Split-Path $project.VersionFile -Leaf) restored to $($project.CurrentVersion)." -ForegroundColor Yellow
        }
        else {
            $result = Invoke-Git @('commit', '-m', "$($settings.Id) v$version", '--', $project.VersionFile)
            if (-not $result.Ok) { Write-Warning "Bump not committed: $($result.Output)" }
            else {
                $committed = $true
                Write-Host "`nBump committed: $($settings.Id) v$version" -ForegroundColor Cyan
                $result = Invoke-Git @('push', 'origin', 'HEAD')
                if (-not $result.Ok) { Write-Warning "Bump not pushed: $($result.Output)`nRerun: git push origin HEAD" }
            }
        }
    }

    # 6. Tags, on the bump commit only: a tag must point at the version it names.
    if ($createTags -and $delivered.Count -gt 0) {
        if (-not $committed) { Write-Warning 'No tag created: the bump is not committed.' }
        else {
            $created = @()
            foreach ($name in $delivered) {
                $result = Invoke-Git @('tag', '-a', $tags[$name], '-m', "$($settings.Id) $version ($name)")
                if ($result.Ok) { $created += $tags[$name] } else { Write-Warning "Tag $($tags[$name]) not created: $($result.Output)" }
            }
            if ($created.Count) {
                $result = Invoke-Git (@('push', 'origin') + $created)
                if ($result.Ok) { Write-Host "Tags pushed: $($created -join ', ')" -ForegroundColor Cyan }
                else { Write-Warning "Tags not pushed: $($result.Output)`nRerun: git push origin $($created -join ' ')" }
            }
        }
    }

    Remove-Item $script:work -Recurse -Force -ErrorAction SilentlyContinue

    if ($failure) {
        $done = if ($delivered.Count) { "Delivered: $($delivered -join ', '). " } else { '' }
        Write-Host "`nFAILED. $done$($failure.Exception.Message)" -ForegroundColor Red
        throw $failure
    }
    Write-Host "`nDone: $($settings.Id) $version delivered to $($delivered -join ', ')." -ForegroundColor Green
}

function Invoke-Migrate {
    $migrations = @(Get-Migrations $settings)
    Write-Host "`nMigrate $($settings.Id) -> $(($environments | ForEach-Object { $_.ToUpper() }) -join ', ')" -ForegroundColor Cyan
    Write-Host "  Scripts  : $($migrations.Count) in $($settings.MigrationsPath)"
    foreach ($name in $environments) {
        $db = $settings.Environments[$name].database
        Write-Host "  $($name.PadRight(9)): $($db.server)/$($db.name)"
    }
    $dbCredentials = Get-DatabaseCredentials $environments
    Confirm-Production $environments

    $migrated = @()
    foreach ($name in $environments) {
        Write-Step "Migrate $($settings.Id) -> $($name.ToUpper())"
        try { Invoke-Migrations $settings.Environments[$name].database $dbCredentials[$name] $migrations }
        catch {
            $done = if ($migrated.Count) { "Migrated: $($migrated -join ', '). " } else { '' }
            Write-Host "`nFAILED. $done$($_.Exception.Message)" -ForegroundColor Red
            throw
        }
        $migrated += $name
    }
    Write-Host "`nDone: $($settings.Id) migrated on $($migrated -join ', ')." -ForegroundColor Green
}

function Test-RemoteServer([string] $envName, $cfg, [string] $computer, $credential) {
    $scope = "$envName/$computer"
    Invoke-Check $scope 'WinRM' { Test-WSMan -ComputerName $computer -ErrorAction Stop | Out-Null; 'reachable' }
    if ((Get-LastCheck).Status -eq 'fail') { return }
    try { $session = New-RemoteSession $computer $credential }
    catch { Add-CheckResult $scope 'Session' 'fail' $_.Exception.Message; return }
    try {
        $user = if ($credential) { $credential.UserName } else { "$env:USERDOMAIN\$env:USERNAME" }
        Add-CheckResult $scope 'Session' 'ok' "connected as $user"
        $results = Invoke-Command -Session $session -ScriptBlock $remoteDoctor -ArgumentList (Get-RemoteArguments $cfg)
        foreach ($result in $results) { Add-CheckResult $scope $result.Name $result.Status $result.Detail }
    }
    catch { Add-CheckResult $scope 'Remote checks' 'fail' $_.Exception.Message }
    finally { Remove-PSSession $session }
}

function Test-Database([string] $envName, $db, $credential) {
    Invoke-Check $envName 'Database' {
        $files = @(Get-Migrations $settings)
        $connection = Open-Database $db $credential
        try {
            $applied = @(Get-AppliedMigrations $connection)
            $pending = @($files | Where-Object { $applied -notcontains $_.Name })
            $missing = @($applied | Where-Object { @($files.Name) -notcontains $_ })
            $state = if ($pending.Count) { "$($pending.Count) pending: $($pending.Name -join ', ')" } else { 'up to date' }
            if ($missing.Count) { return New-CheckWarning "$($db.server)/$($db.name) $state; applied but no longer in the folder: $($missing -join ', ')" }
            "$($db.server)/$($db.name) $state"
        }
        finally { $connection.Dispose() }
    }
}

function Invoke-Doctor {
    $version = $project.CurrentVersion
    if (-not $isOverwrite) {
        try { $version = Get-NextVersion $project.CurrentVersion $Change $settings.DayVersionFormat }
        catch { Add-CheckResult 'all' 'Version' 'fail' $_.Exception.Message }
    }
    $layout = Get-ConfigLayout $settings $project
    $tags = Get-Tags $environments $version
    $createTags = -not $isOverwrite -and -not $NoTag
    Write-Plan $environments $version $layout $tags $createTags

    Write-Step 'Local'
    Invoke-LocalChecks $environments $version $layout $tags $createTags

    $remoteEnvironments = @($environments | Where-Object { Test-RemoteEnvironment $settings.Environments[$_] })
    if ($remoteEnvironments.Count) {
        Write-Step 'Servers'
        $credentials = Get-RemoteCredentials $remoteEnvironments
        foreach ($name in $remoteEnvironments) {
            $cfg = $settings.Environments[$name]
            foreach ($computer in (Get-TargetServers $cfg)) { Test-RemoteServer $name $cfg $computer $credentials[$name] }
        }
    }

    $withDatabase = @($environments | Where-Object { $settings.Environments[$_].database })
    if ($withDatabase.Count) {
        Write-Step 'Databases'
        $dbCredentials = Get-DatabaseCredentials $withDatabase
        foreach ($name in $withDatabase) { Test-Database $name $settings.Environments[$name].database $dbCredentials[$name] }
    }

    $failed = @($script:checks | Where-Object Status -eq 'fail').Count
    $warned = @($script:checks | Where-Object Status -eq 'warn').Count
    $passed = $script:checks.Count - $failed - $warned
    $color = if ($failed) { 'Red' } elseif ($warned) { 'Yellow' } else { 'Green' }
    Write-Host "`nDoctor: $passed ok, $warned warning(s), $failed failure(s). Nothing changed." -ForegroundColor $color
    if ($failed) { throw "doctor: $failed failure(s)." }
}

function Invoke-Restore {
    $name = $environments[0]
    $cfg = $settings.Environments[$name]
    $targets = @(Get-TargetServers $cfg)
    if ($targets.Count -eq 0) { throw "${name}: none of $($Server -join ', ') is a server of this environment ($($cfg.servers -join ', '))." }
    if (-not $Server) { $targets = @(Read-Choice 'Servers' $targets -Multiple) }
    if ($Backup -and $Backup -ne 'latest' -and $targets.Count -gt 1) { throw "-Backup $Backup names one file: pick one server with -Server, or use -Backup latest." }

    $credential = (Get-RemoteCredentials @($name))[$name]
    $sessions = [ordered]@{}
    try {
        # Choose every backup before stopping anything.
        $chosen = [ordered]@{}
        foreach ($computer in $targets) {
            $sessions[$computer] = New-RemoteSession $computer $credential
            $backups = @(Invoke-Command -Session $sessions[$computer] -ScriptBlock $remoteBackups -ArgumentList $cfg.deployPath)
            if ($backups.Count -eq 0) { throw "[$name/$computer] no backup in $($cfg.deployPath)\bak." }
            $chosen[$computer] = if ($Backup -eq 'latest') { $backups[0] }
            elseif ($Backup) {
                $match = $backups | Where-Object Name -eq $Backup
                if (-not $match) { throw "[$name/$computer] $Backup not found. Available: $($backups.Name -join ', ')." }
                $match
            }
            else {
                Read-Choice "Backup to restore on $computer" $backups {
                    '{0}  v{1,-14} {2:yyyy-MM-dd HH:mm}  {3} MB' -f $_.Name, (Get-BackupVersion $_.Name), $_.Date, $_.SizeMB
                } -Default 1
            }
        }

        Write-Host "`nRestore $($settings.Id) ($($settings.Type)) -> $($name.ToUpper())" -ForegroundColor Cyan
        foreach ($computer in $chosen.Keys) {
            $backupFile = $chosen[$computer]
            Write-Host "  $($computer.PadRight(16)): $($backupFile.Name) (v$(Get-BackupVersion $backupFile.Name), $('{0:yyyy-MM-dd HH:mm}' -f $backupFile.Date))"
        }
        if ($cfg.database) { Write-Warning 'The database is not rolled back: the restored version must work with the current schema.' }
        Confirm-Production @($name)

        # One server after the other, stop at the first failure, as a deploy does.
        foreach ($computer in $chosen.Keys) {
            Write-Step "Restore $($chosen[$computer].Name) on $name/$computer"
            Write-Host "[$name/$computer] $(Get-RemoteStepsText)..."
            $arguments = (Get-RemoteArguments $cfg) + @($chosen[$computer].Name, $true, $backupsToKeep, [bool]$KillBlocking)
            $result = Invoke-Command -Session $sessions[$computer] -ScriptBlock $remoteDeploy -ArgumentList $arguments
            Write-Host "[$name/$computer] OK: $result" -ForegroundColor Green
        }
    }
    finally { foreach ($session in $sessions.Values) { Remove-PSSession $session } }
    Write-Host "`nDone: $($settings.Id) restored on $name ($($chosen.Keys -join ', '))." -ForegroundColor Green
}

# --- Main --------------------------------------------------------------------------------------------------------

if ($Help) { Show-Help; return }

if (-not $Command) {
    $Command = Read-Choice 'Command' @($commandDescriptions.Keys) { '{0,-8} {1}' -f $_, $commandDescriptions[$_] }
}

if ($Credential -and $CurrentIdentity) { throw '-Credential and -CurrentIdentity cannot be used together.' }
if ($Backup -and $Command -ne 'restore') { throw '-Backup only applies to restore.' }

# Runs the command for one .deploy file. The functions above read $settings, $project and $environments from the
# script scope.
function Invoke-DeployFile([string] $file) {
    $script:checks.Clear()
    $script:settings = Read-DeploySettings $file
    $script:repoDir = $settings.Directory
    $script:project = Get-ProjectInfo $settings
    $definedNames = @($knownEnvironments | Where-Object { $settings.Environments.Contains($_) })
    $remoteNames = @($definedNames | Where-Object { Test-RemoteEnvironment $settings.Environments[$_] })

    if ($Server -and $remoteNames.Count -eq 0) { throw "-Server only applies to environments with servers (none in $($settings.Id).deploy)." }

    # Environments: the ones asked, otherwise every one for doctor, otherwise a menu.
    $candidates = $definedNames
    if ($Command -eq 'migrate') {
        $candidates = @($candidates | Where-Object { $settings.Environments[$_].database })
        if ($candidates.Count -eq 0) { throw "No environment of $($settings.Id).deploy has a database." }
    }
    # Backups exist only where files are replaced on servers.
    if ($Command -eq 'restore') {
        $candidates = $remoteNames
        if ($candidates.Count -eq 0) { throw "restore needs servers: no environment of $($settings.Id).deploy has any ({version} folders keep the previous versions)." }
    }
    if ($Environment) {
        foreach ($name in $Environment) {
            if ($candidates -notcontains $name) {
                if ($Command -eq 'migrate' -and $settings.Environments.Contains($name)) { throw "Environment '$name' has no database in $($settings.Id).deploy." }
                if ($Command -eq 'restore' -and $settings.Environments.Contains($name)) { throw "Environment '$name' has no servers in $($settings.Id).deploy: nothing to restore." }
                throw "Environment '$name' is not defined in $($settings.Id).deploy."
            }
        }
        $script:environments = @($knownEnvironments | Where-Object { $Environment -contains $_ })   # always test, rec, prod order
    }
    elseif ($Command -eq 'doctor') { $script:environments = $candidates }
    else { $script:environments = @(Read-Choice "Environment of $($settings.Id)" $candidates -Multiple:($Command -ne 'restore')) }
    if ($Command -eq 'restore' -and $environments.Count -ne 1) { throw 'restore takes one environment at a time.' }

    switch ($Command) {
        'deploy'  { Invoke-Deploy }
        'migrate' { Invoke-Migrate }
        'doctor'  { Invoke-Doctor }
        'restore' { Invoke-Restore }
    }
}

# One file after the other. A failure is reported and the next file still runs; a cancel stops everything.
$files = @(Find-DeployFiles $DeployFile)
$results = [ordered]@{}
foreach ($file in $files) {
    $leaf = Split-Path $file -Leaf
    if ($files.Count -gt 1) { Write-Host "`n##### $leaf #####" -ForegroundColor Magenta }
    try {
        Invoke-DeployFile $file
        $results[$leaf] = $null
    }
    catch {
        if ($_.Exception -is [OperationCanceledException]) { throw }
        if ($files.Count -eq 1) { throw }
        Write-Host "`n$leaf FAILED: $($_.Exception.Message)" -ForegroundColor Red
        $results[$leaf] = $_.Exception.Message
    }
}

if ($files.Count -gt 1) {
    Write-Host "`n##### Summary: $Command #####" -ForegroundColor Magenta
    foreach ($leaf in $results.Keys) {
        if ($null -eq $results[$leaf]) { Write-Host "  [OK  ] $leaf" -ForegroundColor Green }
        else { Write-Host "  [FAIL] ${leaf}: $($results[$leaf])" -ForegroundColor Red }
    }
    $failedCount = @($results.Values | Where-Object { $null -ne $_ }).Count
    if ($failedCount) { throw "$failedCount of $($files.Count) deploy files failed." }
}
