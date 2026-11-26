# Deploys a project described by a .deploy file (JSON, see deploy.schema.json): version bump, build, staging per
# environment, delivery, commit of the bump, then one git tag per deployed environment: {id}/{environment}/v{version}.
# Unifies deploy.ps1 and deploy-app.ps1 (One) and deploy-bmc.ps1 (Roederer_CartesTP). Run with -h for every option.
#
#   .\Deploy.ps1 -h
#   .\Deploy.ps1 -Environment rec                                    # the only .deploy file of the current folder
#   .\Deploy.ps1 Company.Worker.deploy -Environment test,rec -Change patch
#   .\Deploy.ps1 Company.Worker.deploy -Environment prod -Overwrite  # redeploy the current version
#   .\Deploy.ps1 Company.Worker.deploy -Environment rec -WhatIf      # plan only, nothing touched
#
# Requirements: git; .NET SDK (SDK-style projects) or Visual Studio (old-style projects, MSBuild through vswhere).
# Remote types: WinRM to the servers, admin rights there, WebAdministration module for iis, 7-Zip on the servers
# (otherwise .NET zip backups).
# Written for Windows PowerShell 5.1: no ternary, no ?? operator.

[CmdletBinding(SupportsShouldProcess)]
param(
    # Path to the .deploy file. Default: the only *.deploy file of the current folder.
    [Parameter(Position = 0)][string] $DeployFile,
    [ValidateSet('test', 'rec', 'prod')][string[]] $Environment,
    [ValidateSet('major', 'minor', 'patch')][string] $Change = 'minor',
    [switch] $Overwrite,
    [switch] $NoTag,
    [string[]] $Server,
    [pscredential] $Credential,
    [switch] $CurrentIdentity,
    [switch] $KillBlocking,
    [switch] $Yes,
    [Alias('h')][switch] $Help
)

$ErrorActionPreference = 'Stop'
$knownEnvironments = @('test', 'rec', 'prod')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function Show-Help {
    Write-Host @'

Deploy.ps1 - deploys the project described by a .deploy file

USAGE
  .\Deploy.ps1 [[-DeployFile] <file.deploy>] -Environment <test|rec|prod>[,...] [options]

PARAMETERS
  -DeployFile <path>      .deploy file (JSON). Its name without extension is the id used in tags.
                          Default: the only *.deploy file of the current folder.
  -Environment <list>     test, rec, prod. Several allowed (test,rec), delivered in that order.
                          Each one must be defined in the "environments" section of the .deploy file.
  -Change <part>          major, minor (default) or patch. Bumps that part of the version, lower parts reset.
                            dayVersionFormat false: 1.4.2 -> major 2.0.0, minor 1.5.0, patch 1.4.3
                            dayVersionFormat true : {major}.{yy}.{MMdd}.{minor}
                              major       -> major + 1, today, 0
                              minor/patch -> today; minor + 1 on the same day, otherwise 0
  -Overwrite              Redeploys the current version: no bump, no commit, no tag. Replaces an existing
                          version folder or package.
  -NoTag                  Does not create or push tags. The bump is still committed and pushed.
  -WhatIf                 Shows the plan and checks the settings, changes nothing.
  -h, -Help               Shows this help.

  Remote types only (service, iis):
  -Server <list>          Restricts delivery to these servers (they must be listed in the environment).
  -Credential <cred>      Account for every environment, instead of asking the password of "user".
  -CurrentIdentity        Connects with the current Windows identity, asks no password.
  -KillBlocking           service: kills the processes still running from the folder instead of refusing.

  -Yes                    Skips the prod confirmation (type PROD).

PIPELINE
  1. Bump the version in the csproj (or Properties\AssemblyInfo.cs for old-style projects). Skipped with -Overwrite.
  2. Build: nuget -> pack, application -> build, service/iis -> publish (FolderProfile.pubxml when present).
  3. Stage per environment: copy the output, remove the other environments' config files, copy
     App.<env>.config (application) or appsettings.<env>.json (service, iis) over the active file, check the
     built version. Skipped for nuget, and when the project has no environment config file.
  4. Deliver per environment, stop at the first failure:
       nuget       copy the .nupkg to the feed folder, or dotnet nuget push to an http(s) feed
       application copy to deployPath ({version} placeholder allowed)
       service/iis per server: stop, back up into bak\, replace, start, verify
  5. Commit and push the bump, if at least one environment was delivered. Otherwise the bump is undone.
  6. Tag {id}/{environment}/v{version} for each delivered environment, and push the tags.

EXAMPLES
  .\Deploy.ps1 -Environment rec
  .\Deploy.ps1 Company.Worker.deploy -Environment test,rec -Change patch
  .\Deploy.ps1 Company.Api.deploy -Environment prod -Server srv-prod-01
  .\Deploy.ps1 Company.Desktop.deploy -Environment prod -Overwrite -Yes
  .\Deploy.ps1 Company.Core.deploy -Environment test -WhatIf

The .deploy format is described in deploy.schema.json, next to this script.

'@
}

if ($Help) { Show-Help; return }
if (-not $Environment) { Show-Help; throw '-Environment is required.' }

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

function Find-DeployFile([string] $path) {
    if ($path) {
        if (-not (Test-Path $path -PathType Leaf)) { throw "Deploy file not found: $path" }
        return (Resolve-Path $path).Path
    }
    $found = @(Get-ChildItem -Path (Get-Location) -Filter '*.deploy' -File | Where-Object Extension -eq '.deploy')
    if ($found.Count -eq 1) { return $found[0].FullName }
    if ($found.Count -eq 0) { throw "No .deploy file in $(Get-Location). Pass one with -DeployFile." }
    throw "Several .deploy files in $(Get-Location): $($found.Name -join ', '). Pass one with -DeployFile."
}

# Checks what deploy.schema.json requires, so that a typo is refused before anything is built.
function Read-DeploySettings([string] $file) {
    $leaf = Split-Path $file -Leaf
    try { $json = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "${leaf}: invalid JSON ($($_.Exception.Message))." }

    $names = @($json.PSObject.Properties.Name)
    $unknown = @($names | Where-Object { @('$schema', 'deployVersion', 'type', 'targetPath', 'dayVersionFormat', 'environments') -notcontains $_ })
    if ($unknown.Count) { throw "${leaf}: unknown properties: $($unknown -join ', ')." }
    foreach ($required in 'type', 'targetPath', 'environments') {
        if ($names -notcontains $required) { throw "${leaf}: '$required' is required." }
    }
    if ($null -ne $json.deployVersion -and $json.deployVersion -ne 1) { throw "${leaf}: deployVersion $($json.deployVersion) is not supported (1 only)." }
    if (@('nuget', 'application', 'service', 'iis') -notcontains $json.type) { throw "${leaf}: type '$($json.type)' must be nuget, application, service or iis." }
    if ($null -ne $json.dayVersionFormat -and $json.dayVersionFormat -isnot [bool]) { throw "${leaf}: dayVersionFormat must be true or false." }

    $fields = switch ($json.type) {
        'service' { @{ Required = @('servers', 'deployPath', 'logsPath', 'user', 'serviceName'); Optional = @('backupsToKeep') } }
        'iis'     { @{ Required = @('servers', 'deployPath', 'logsPath', 'user', 'siteName', 'appPoolName', 'healthUrl'); Optional = @('backupsToKeep') } }
        default   { @{ Required = @('deployPath'); Optional = @() } }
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
        if ($null -ne $cfg.backupsToKeep -and $cfg.backupsToKeep -lt 1) { throw "${leaf}: environments.$name.backupsToKeep must be at least 1." }
        if ($json.type -eq 'iis' -and $cfg.healthUrl -notmatch '^https?://') { throw "${leaf}: environments.$name.healthUrl must be an http(s) URL." }
        $environments[$name] = $cfg
    }
    if ($environments.Count -eq 0) { throw "${leaf}: at least one environment is required." }

    [pscustomobject]@{
        Id               = [IO.Path]::GetFileNameWithoutExtension($file)
        Type             = $json.type
        TargetPath       = $json.targetPath
        DayVersionFormat = [bool]$json.dayVersionFormat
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

function Invoke-Build($settings, $project, [string] $output, [string] $version) {
    if ($project.IsSdk) {
        $verb = switch ($settings.Type) { 'nuget' { 'pack' } 'application' { 'build' } default { 'publish' } }
        # A private feed with expired credentials (401) must not block the restore.
        $arguments = @($verb, $project.Path, '-c', 'Release', '-o', $output, '--nologo', '-p:RestoreIgnoreFailedSources=true')
        if ($settings.Type -eq 'nuget') { $arguments += "-p:PackageVersion=$version" }
        if ($verb -eq 'publish' -and (Test-Path (Join-Path $project.Directory 'Properties\PublishProfiles\FolderProfile.pubxml'))) {
            $arguments += '-p:PublishProfile=FolderProfile'
        }
        & dotnet @arguments
        if ($LASTEXITCODE -ne 0) { throw "dotnet $verb failed (code $LASTEXITCODE)." }
        return
    }

    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) { throw 'Old-style project: Visual Studio (vswhere) is required for the build.' }
    $msbuild = & $vswhere -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
    if (-not $msbuild) { throw 'MSBuild not found.' }
    $arguments = @($project.Path, '/p:Configuration=Release', '/v:minimal', '/nologo')
    $arguments += switch ($settings.Type) {
        'nuget' { '/t:Rebuild,Pack', "/p:PackageOutputPath=$output", "/p:PackageVersion=$version" }
        'application' { '/t:Rebuild', "/p:OutDir=$output" }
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

function Resolve-LocalTarget($cfg, [string] $version) { $cfg.deployPath.Replace('{version}', $version) }

# Refusals of a local delivery that can be known before building.
function Test-LocalTarget($settings, $cfg, [string] $version, [string] $envName) {
    $target = Resolve-LocalTarget $cfg $version
    if ($settings.Type -eq 'nuget') {
        if ($target -notmatch '^https?://' -and -not (Test-Path $target -PathType Container)) { throw "${envName}: feed folder not found: $target" }
        return
    }
    if ($cfg.deployPath -like '*{version}*') {
        if ((Test-Path $target) -and -not $Overwrite) { throw "${envName}: $target already exists. Bump the version, or rerun with -Overwrite." }
        return
    }
    # A folder without {version} is shared (plugins folder, ...): it must already exist.
    if (-not (Test-Path $target -PathType Container)) { throw "${envName}: target folder not found: $target" }
}

function Publish-Local($settings, $project, $cfg, [string] $source, [string] $version) {
    $target = Resolve-LocalTarget $cfg $version
    if ($settings.Type -eq 'nuget') {
        if ($target -match '^https?://') {
            & dotnet nuget push $source --source $target
            if ($LASTEXITCODE -ne 0) { throw "dotnet nuget push failed (code $LASTEXITCODE)." }
            return "pushed to $target"
        }
        $destination = Join-Path $target (Split-Path $source -Leaf)
        if ((Test-Path $destination) -and -not $Overwrite) { throw "$destination already exists. Rerun with -Overwrite." }
        Copy-Item $source $destination -Force
        return "copied to $destination"
    }

    if ($cfg.deployPath -like '*{version}*') {
        if (Test-Path $target) {
            if (-not $Overwrite) { throw "$target already exists. Rerun with -Overwrite." }
            Remove-Item $target -Recurse -Force
        }
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Copy-Item (Join-Path $source '*') $target -Recurse -Force
        return "copied to $target"
    }

    # Shared folder: files are copied over, nothing is deleted (other projects may live there).
    $mainName = Split-Path (Get-MainBinary $source $project $settings.Type) -Leaf
    $deployed = Join-Path $target $mainName
    if ((Test-Path $deployed) -and -not $Overwrite -and
        (ConvertTo-ComparableVersion (Get-Item $deployed).VersionInfo.FileVersion) -eq (ConvertTo-ComparableVersion $version)) {
        throw "$deployed is already $version. Rerun with -Overwrite."
    }
    Copy-Item (Join-Path $source '*') $target -Recurse -Force
    try { Assert-Version $deployed $version } catch { throw "After the copy: $($_.Exception.Message) A file may be locked." }
    "copied to $target"
}

function Get-TargetServers($cfg) {
    @($cfg.servers | Where-Object { -not $Server -or $Server -contains $_ })
}

# --- Remote delivery (runs on each server) -------------------------------------------------------------------------
$remoteDeploy = {
    param($type, $root, $logsPath, $serviceName, $siteName, $appPoolName, $healthUrl, $zip, $backupsToKeep, $killBlocking)
    $ErrorActionPreference = 'Stop'
    $root = $root.TrimEnd('\')
    $bak = Join-Path $root 'bak'
    $hint = "Logs: $logsPath. Backup of the previous version: $bak."

    function Start-Target {
        if ($type -eq 'iis') { Start-WebAppPool -Name $appPoolName; Start-Website -Name $siteName }
        else { Start-Service -Name $serviceName }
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
        if ($site.State -ne 'Stopped') { Stop-Website -Name $siteName }
        if ((Get-WebAppPoolState -Name $appPoolName).Value -ne 'Stopped') { Stop-WebAppPool -Name $appPoolName }
        $deadline = (Get-Date).AddSeconds(90)
        while ((Get-WebAppPoolState -Name $appPoolName).Value -ne 'Stopped') {
            if ((Get-Date) -gt $deadline) { Start-Website -Name $siteName; throw "Pool '$appPoolName' did not stop within 90 s. Nothing changed." }
            Start-Sleep -Seconds 1
        }
    }
    else {
        $definition = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
        if (-not $definition) { throw "Service '$serviceName' not found. Nothing changed." }
        $exe = if ($definition.PathName -match '^\s*"?([^"]+?\.exe)') { $Matches[1] } else { $definition.PathName }
        if (-not $exe.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Service '$serviceName' runs '$exe', outside '$root'. Nothing changed: fix deployPath or the service (sc config)."
        }
        $service = Get-Service -Name $serviceName
        if ($service.Status -ne 'Stopped') {
            Stop-Service -Name $serviceName -Force
            try { $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(90)) }
            catch { throw "Service '$serviceName' did not stop within 90 s. Nothing changed." }
        }
        $blocking = @(Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) })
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

    # 3. Back up the whole folder, bak excluded. Only the backups made by this script rotate.
    try {
        $content = @(Get-ChildItem $root -Force -ErrorAction SilentlyContinue | Where-Object Name -ne 'bak')
        if ($content.Count -gt 0) {
            New-Item -ItemType Directory -Path $bak -Force | Out-Null
            $name = 'backup_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
            $7z = 'C:\Program Files\7-Zip\7z.exe'
            if (Test-Path $7z) {
                & $7z a -t7z -mx=3 '-x!bak' (Join-Path $bak "$name.7z") (Join-Path $root '*') | Out-Null
                if ($LASTEXITCODE -gt 1) { throw "7-Zip failed (code $LASTEXITCODE)." }
            }
            else {
                # Not Compress-Archive: its module does not load on every server.
                Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
                $prefixBak = "$bak\"
                $archive = [IO.Compression.ZipFile]::Open((Join-Path $bak "$name.zip"), 'Create')
                try {
                    Get-ChildItem $root -Recurse -File -Force |
                        Where-Object { -not $_.FullName.StartsWith($prefixBak, [StringComparison]::OrdinalIgnoreCase) } |
                        ForEach-Object {
                            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $_.FullName, $_.FullName.Substring($root.Length + 1).Replace('\', '/'), 'Optimal')
                        }
                }
                finally { $archive.Dispose() }
            }
            Get-ChildItem $bak -File -Filter 'backup_*' | Sort-Object LastWriteTime -Descending | Select-Object -Skip $backupsToKeep | Remove-Item -Force
        }
    }
    catch {
        Start-Target
        throw "Backup failed: $($_.Exception.Message) Restarted, nothing changed."
    }

    # 4. Remove the old files. bak and the machine override (appsettings.<machine>.json) stay: the package never
    #    contains them.
    $keep = @('bak', "appsettings.$env:COMPUTERNAME.json")
    try {
        Get-ChildItem $root -Force | Where-Object { $keep -notcontains $_.Name } | Remove-Item -Recurse -Force
        # 5. Uncompress the package sent before the stop.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $root)
    }
    catch { throw "Replacing the files failed: $($_.Exception.Message) $hint" }
    Remove-Item (Split-Path $zip) -Recurse -Force

    # 6. Start and verify.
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

function Publish-Remote($settings, [string] $envName, $cfg, [string] $package, $credential) {
    $zip = Join-Path $script:work "$envName.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($package, $zip, 'Optimal', $false)
    $keep = if ($cfg.backupsToKeep) { [int]$cfg.backupsToKeep } else { 5 }
    # One server after the other, stop at the first failure: the next ones keep running the previous version.
    foreach ($target in (Get-TargetServers $cfg)) {
        Write-Host "[$envName/$target] sending the package..."
        $connection = @{ ComputerName = $target }
        if ($credential) { $connection.Credential = $credential }
        $session = New-PSSession @connection
        try {
            $remoteZip = Invoke-Command -Session $session -ScriptBlock {
                $folder = Join-Path ([IO.Path]::GetTempPath()) ('deploy_' + [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $folder | Out-Null
                Join-Path $folder 'package.zip'
            }
            Copy-Item $zip -Destination $remoteZip -ToSession $session
            Write-Host "[$envName/$target] stop, backup, replace, start..."
            $result = Invoke-Command -Session $session -ScriptBlock $remoteDeploy -ArgumentList $settings.Type, $cfg.deployPath, $cfg.logsPath,
                $cfg.serviceName, $cfg.siteName, $cfg.appPoolName, $cfg.healthUrl, $remoteZip, $keep, [bool]$KillBlocking
            Write-Host "[$envName/$target] OK: $result" -ForegroundColor Green
        }
        finally { Remove-PSSession $session }
    }
}

# --- Checks: everything that can be refused is refused before anything changes -------------------------------------
$settings = Read-DeploySettings (Find-DeployFile $DeployFile)
$script:repoDir = $settings.Directory
$isRemote = @('service', 'iis') -contains $settings.Type
$environments = @($knownEnvironments | Where-Object { $Environment -contains $_ })   # always test, rec, prod order

foreach ($name in $environments) {
    if (-not $settings.Environments.Contains($name)) { throw "Environment '$name' is not defined in $($settings.Id).deploy." }
}
if ($Server -and -not $isRemote) { throw '-Server only applies to service and iis.' }
if ($Credential -and $CurrentIdentity) { throw '-Credential and -CurrentIdentity cannot be used together.' }
if ($Overwrite -and $PSBoundParameters.ContainsKey('Change')) { Write-Warning '-Change is ignored with -Overwrite: the current version is redeployed.' }

$project = Get-ProjectInfo $settings
$version = if ($Overwrite) { $project.CurrentVersion } else { Get-NextVersion $project.CurrentVersion $Change $settings.DayVersionFormat }
$layout = Get-ConfigLayout $settings $project

foreach ($name in $environments) {
    $cfg = $settings.Environments[$name]
    if ($layout -and -not $layout.Files.ContainsKey($name)) {
        throw "${name}: $($layout.Format -f $name) not found next to $(Split-Path $project.Path -Leaf)."
    }
    if ($isRemote) {
        if ((Get-TargetServers $cfg).Count -eq 0) { throw "${name}: none of $($Server -join ', ') is a server of this environment ($($cfg.servers -join ', '))." }
    }
    else { Test-LocalTarget $settings $cfg $version $name }
}

$tags = [ordered]@{}
foreach ($name in $environments) { $tags[$name] = "$($settings.Id)/$name/v$version" }
$createTags = -not $Overwrite -and -not $NoTag
if (-not $Overwrite) {
    if (-not (Invoke-Git @('rev-parse', '--is-inside-work-tree')).Ok) { throw "$($settings.Directory) is not in a git repository: the bump can't be committed." }
    if ((Invoke-Git @('status', '--porcelain', '--', $project.VersionFile)).Output) {
        throw "$(Split-Path $project.VersionFile -Leaf) has uncommitted changes: commit or stash them, it is committed with the bump."
    }
    if ($createTags) {
        foreach ($tag in $tags.Values) {
            if ((Invoke-Git @('rev-parse', '-q', '--verify', "refs/tags/$tag")).Ok) { throw "Tag $tag already exists: this version was already deployed." }
        }
    }
}

# --- Plan ----------------------------------------------------------------------------------------------------
$account = if ($Credential) { $Credential.UserName } elseif ($CurrentIdentity) { "$env:USERDOMAIN\$env:USERNAME (current identity)" } else { $null }
Write-Host "`nDeploy $($settings.Id) ($($settings.Type)) -> $(($environments | ForEach-Object { $_.ToUpper() }) -join ', ')" -ForegroundColor Cyan
Write-Host "  Project  : $($project.Path)"
if ($Overwrite) { Write-Host "  Version  : $version (overwrite: no bump, no commit, no tag)" }
else { Write-Host "  Version  : $($project.CurrentVersion) -> $version ($Change, in $(Split-Path $project.VersionFile -Leaf))" }
Write-Host "  Config   : $(if ($layout) { $layout.Format -f '<env>' } else { 'none staged' })"
foreach ($name in $environments) {
    $cfg = $settings.Environments[$name]
    if ($isRemote) {
        $what = if ($settings.Type -eq 'iis') { "site $($cfg.siteName), pool $($cfg.appPoolName), $($cfg.healthUrl)" } else { "service $($cfg.serviceName)" }
        $user = if ($account) { $account } else { $cfg.user }
        Write-Host "  $($name.PadRight(9)): $((Get-TargetServers $cfg) -join ', ') - $($cfg.deployPath) - $what - as $user"
    }
    else { Write-Host "  $($name.PadRight(9)): $(Resolve-LocalTarget $cfg $version)" }
}
Write-Host "  Tags     : $(if ($createTags) { $tags.Values -join ', ' } else { 'none' })"
if (-not $Overwrite -and (Invoke-Git @('status', '--porcelain', '--untracked-files=no')).Output) {
    Write-Warning 'The working tree has uncommitted changes: they are built, but only the bump is committed.'
}

if ($WhatIfPreference) {
    Write-Host "`n[WhatIf] Settings checked. Nothing was bumped, built or delivered." -ForegroundColor Yellow
    return
}

# --- Ask once, up front ----------------------------------------------------------------------------------------
$credentials = @{}
if ($isRemote -and -not $CurrentIdentity) {
    foreach ($name in $environments) {
        if ($Credential) { $credentials[$name] = $Credential; continue }
        $user = $settings.Environments[$name].user
        $credentials[$name] = Get-Credential -UserName $user -Message "Deployment account for $($name.ToUpper())"
        if (-not $credentials[$name]) { throw 'Cancelled: no credential given.' }
    }
}
if ($environments -contains 'prod' -and -not $Yes) {
    if ((Read-Host "`nProduction included. Type PROD to confirm") -ne 'PROD') { throw 'Cancelled.' }
}

# --- Run -------------------------------------------------------------------------------------------------------
$script:work = Join-Path ([IO.Path]::GetTempPath()) ("deploy_{0}_{1}" -f $settings.Id, (Get-Date -Format 'yyyyMMddHHmmss'))
New-Item -ItemType Directory -Path $script:work | Out-Null
$originalVersionFile = $null
$delivered = @()
$failure = $null
try {
    # 1. Bump
    if (-not $Overwrite) {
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

    # 3-4. Stage and deliver, environment by environment.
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
            if ($isRemote) { Publish-Remote $settings $name $cfg $source $credentials[$name] }
            else { Write-Host "OK: $(Publish-Local $settings $project $cfg $source $version)" -ForegroundColor Green }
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
