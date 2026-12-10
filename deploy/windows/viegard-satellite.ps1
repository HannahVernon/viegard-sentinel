<#
.SYNOPSIS
Installs, upgrades, and reports status for a Viegard Windows satellite.

.DESCRIPTION
Publishes Viegard.PipelineHost as a self-contained win-x64 application, configures it for the sources role only, stores the PostgreSQL password in a locked local secret file, and registers the host as a client-specific Windows service.  The script is written for Windows PowerShell 5.1.  MDaemon is the only implemented client profile today.

.PARAMETER Command
The command to run: install, upgrade, status, register-autoupgrade, or unregister-autoupgrade.

.PARAMETER Client
The satellite client profile to install, upgrade, or query.  Valid value today: MDaemon.

.PARAMETER InstallDir
The installation directory.  The default is C:\Program Files\Viegard Satellite\<Client>.  The app is published under the app subdirectory and secrets are stored under the secrets subdirectory.

.PARAMETER RepoDir
The managed clone directory shared by all client profiles on this host.  The default is C:\Program Files\Viegard Satellite\repo.  Install, upgrade, and register-autoupgrade create the clone here when it does not exist, and all git and publish operations use it.  Placing the clone under Program Files keeps every ancestor directory admin-writable only.

.PARAMETER CloneUrl
The repository URL used to create the managed clone when it does not exist.  When omitted, the URL is read from origin of the clone containing the running script.

.PARAMETER MDaemonRoot
The MDaemon root folder.  The default prompt value is C:\MDaemon and the folder must contain a Logs subfolder.

.PARAMETER LogDirectory
The MDaemon log directory.  The default is the Logs subfolder under MDaemonRoot.

.PARAMETER PostgresHost
The PostgreSQL host that the satellite should write to.

.PARAMETER PostgresPort
The PostgreSQL TCP port.

.PARAMETER PostgresDatabase
The PostgreSQL database name.

.PARAMETER PostgresUsername
The least-privilege PostgreSQL role used by this satellite.

.PARAMETER PostgresPassword
The PostgreSQL password as a SecureString.  It is written only to the local secret file when that file does not already exist.

.PARAMETER PostgresSchema
The PostgreSQL schema containing Viegard objects.

.PARAMETER PostgresSslMode
TLS mode for the PostgreSQL connection: Require, VerifyCA, or VerifyFull (default).  VerifyFull needs a server certificate whose name matches PostgresHost.

.PARAMETER PostgresRootCertificate
Optional path of a PEM root certificate that signed the PostgreSQL server certificate.  Requires VerifyCA or VerifyFull.

.PARAMETER InstanceId
The required unique Viegard host instance id for this MDaemon host.

.PARAMETER HostUpgradeTarget
The Admin UI upgrade target claimed by this satellite.  Defaults to the lowercase Windows computer name and must not be vm.

.PARAMETER MDaemonLogKinds
The MDaemon log kinds to enable.  Valid values are SmtpIn, SmtpOut, Imap, Pop3, Screening, and DynamicScreening.  Omit for an interactive prompt defaulting to all supported kinds.

.PARAMETER ServiceAccount
The Windows service account choice: VirtualAccount, LocalService, or Custom.  VirtualAccount is recommended and uses NT SERVICE\<service name> with no password.

.PARAMETER CustomServiceAccountName
The account name used when ServiceAccount is Custom, for example DOMAIN\viegard-satellite.

.PARAMETER CustomServiceAccountPassword
The password used when ServiceAccount is Custom.

.PARAMETER Force
For install, replace an existing appsettings.Production.json without prompting.  For upgrade, republish even when git reports no incoming commits.

.PARAMETER Daily
For register-autoupgrade, create a daily scheduled task instead of the default weekly Sunday task.

.PARAMETER Time
For register-autoupgrade, the local start time in HH:mm format.  The default is 03:30.

.PARAMETER Yes
Treat confirmation prompts as approved.  Use only for automation where the disruptive steps are intentional.

.PARAMETER RequireSigned
For install and upgrade (and baked into the scheduled task by register-autoupgrade), verify the target commit, or the annotated tag named by -Pin, with git verify-commit or git verify-tag against an SSH allowed-signers file before anything is published as SYSTEM.  Fails closed: a missing file, missing ssh-keygen, or a bad or unknown signature stops the command without changing the working tree.  Without this switch the update is unverified and the script warns, unless the default allowed-signers file exists, which turns verification on for every invocation (including the UI-driven launch, which passes no flags).

.PARAMETER AllowedSignersFile
The allowed-signers file used with -RequireSigned.  The default is C:\Program Files\Viegard Satellite\allowed_signers.  Only SYSTEM and Administrators may own or modify it.

.PARAMETER Pin
Deploy exactly this commit SHA or tag instead of the tracked branch tip.  The clone is left on a detached HEAD.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("install", "upgrade", "status", "register-autoupgrade", "unregister-autoupgrade")]
    [string]$Command,

    [string]$Client,

    [string]$InstallDir,

    [string]$RepoDir,

    [string]$CloneUrl,

    [string]$MDaemonRoot,

    [string]$LogDirectory,

    [string]$PostgresHost,

    [ValidateRange(1, 65535)]
    [int]$PostgresPort = 5432,

    [string]$PostgresDatabase = "viegard",

    [string]$PostgresUsername,

    [securestring]$PostgresPassword,

    [string]$PostgresSchema = "viegard",

    [ValidateSet("Require", "VerifyCA", "VerifyFull")]
    [string]$PostgresSslMode = "VerifyFull",

    [string]$PostgresRootCertificate,

    [string]$InstanceId,

    [string]$HostUpgradeTarget,

    [string[]]$MDaemonLogKinds,

    [string]$ServiceAccount,

    [string]$CustomServiceAccountName,

    [securestring]$CustomServiceAccountPassword,

    [switch]$Force,

    [switch]$Daily,

    [string]$Time = "03:30",

    [switch]$Yes,

    [switch]$RequireSigned,

    [string]$AllowedSignersFile,

    [string]$Pin
)

Set-StrictMode -Version 2.0

$script:DefaultInstallRoot = "C:\Program Files\Viegard Satellite"
$script:DatabasePasswordSecretName = "viegard-db-password"
$script:ProvidedParameters = @{}
$script:ClientProfile = $null
$script:ServiceName = $null
$script:ServiceDisplayName = $null
$script:ServiceDescription = $null
$script:DeployedCommitFileName = ".deployed-commit"
$script:AutoUpgradeTaskNamePrefix = "ViegardSatellite"
$script:AutoUpgradeTaskNameSuffix = "AutoUpgrade"
$script:HostUpgradeStateRootName = "Viegard"

foreach ($providedName in $PSBoundParameters.Keys) {
    $script:ProvidedParameters[$providedName] = $true
}

function Test-ParameterProvided {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    return $script:ProvidedParameters.ContainsKey($Name)
}

function Write-ColorLine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $true)]
        [System.ConsoleColor]$Color,

        [bool]$ErrorStream = $false
    )

    $previousColor = [Console]::ForegroundColor
    try {
        [Console]::ForegroundColor = $Color
        if ($ErrorStream) {
            [Console]::Error.WriteLine("[viegard] " + $Message)
        }
        else {
            [Console]::Out.WriteLine("[viegard] " + $Message)
        }
    }
    finally {
        [Console]::ForegroundColor = $previousColor
    }
}

function Write-InfoLine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    Write-ColorLine -Message $Message -Color Cyan
}

function Write-WarnLine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    Write-ColorLine -Message $Message -Color Yellow -ErrorStream $true
}

function Stop-WithMessage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    Write-ColorLine -Message $Message -Color Red -ErrorStream $true
    exit 1
}

function Write-Usage {
    $lines = @(
        "Usage: .\deploy\windows\viegard-satellite.ps1 <install|upgrade|status|register-autoupgrade|unregister-autoupgrade> -Client MDaemon [options]",
        "",
        "Install example:",
        "  .\deploy\windows\viegard-satellite.ps1 install -Client MDaemon -InstanceId mdaemon-MAIL01",
        "",
        "Automation example:",
        "  .\deploy\windows\viegard-satellite.ps1 install -Yes -Client MDaemon -ServiceAccount VirtualAccount -MDaemonRoot C:\MDaemon -PostgresHost 192.0.2.10 -PostgresUsername viegard_sat_mail01 -PostgresPassword (Read-Host -AsSecureString) -InstanceId mdaemon-MAIL01 -HostUpgradeTarget mail01",
        "",
        "Auto-upgrade example:",
        "  .\deploy\windows\viegard-satellite.ps1 register-autoupgrade -Client MDaemon -Time 03:30",
        "",
        "Run Get-Help .\deploy\windows\viegard-satellite.ps1 -Detailed for all parameters."
    )

    foreach ($line in $lines) {
        [Console]::Out.WriteLine($line)
    }
}

function Get-ClientProfiles {
    $profiles = @{}
    $profiles["MDaemon"] = [pscustomobject]@{
        Name = "MDaemon"
        ServiceName = "ViegardSatelliteMDaemon"
        DisplayName = "Viegard Satellite Pipeline (MDaemon)"
        Description = "Viegard satellite pipeline for MDaemon log ingestion."
        InstanceIdPrefix = "mdaemon"
        CollectSettings = { Get-MDaemonProfileSettings }
        BuildSourcesConfiguration = { param($ProfileSettings) New-MDaemonSourcesConfiguration -ProfileSettings $ProfileSettings }
        ReadSettingsFromConfiguration = { param($Configuration) Get-MDaemonProfileSettingsFromConfiguration -Configuration $Configuration }
        GetSummaryLines = {
            param($ProfileSettings)
            return @(
                "  Log dir:      " + $ProfileSettings.LogDirectory,
                "  Log kinds:    " + (($ProfileSettings.MDaemonLogKinds) -join ", ")
            )
        }
    }

    return $profiles
}

function Get-ValidClientNames {
    $profiles = Get-ClientProfiles
    return @($profiles.Keys | Sort-Object)
}

function Resolve-ClientProfile {
    $profiles = Get-ClientProfiles
    $validClients = Get-ValidClientNames
    $validClientList = $validClients -join ", "

    if (Test-ParameterProvided -Name "Client") {
        if ([string]::IsNullOrWhiteSpace($Client)) {
            Stop-WithMessage "Client is required.  Valid values: $validClientList"
        }

        foreach ($validClient in $validClients) {
            if ($validClient.Equals($Client, [StringComparison]::OrdinalIgnoreCase)) {
                return $profiles[$validClient]
            }
        }

        Stop-WithMessage "Unknown client '$Client'.  Valid values: $validClientList"
    }

    while ($true) {
        $candidate = Read-TextValue -Prompt ("Client profile.  Valid values: " + $validClientList) -DefaultValue "MDaemon"
        foreach ($validClient in $validClients) {
            if ($validClient.Equals($candidate, [StringComparison]::OrdinalIgnoreCase)) {
                return $profiles[$validClient]
            }
        }

        Write-WarnLine "Unknown client '$candidate'.  Valid values: $validClientList"
    }
}

function Initialize-ClientProfile {
    $script:ClientProfile = Resolve-ClientProfile
    $script:ServiceName = $script:ClientProfile.ServiceName
    $script:ServiceDisplayName = $script:ClientProfile.DisplayName
    $script:ServiceDescription = $script:ClientProfile.Description
}

function Get-ServiceAccountChoices {
    return @("VirtualAccount", "LocalService", "Custom")
}

function Resolve-ServiceAccountChoice {
    $choices = Get-ServiceAccountChoices
    $choiceList = $choices -join ", "

    if (Test-ParameterProvided -Name "ServiceAccount") {
        if ([string]::IsNullOrWhiteSpace($ServiceAccount)) {
            Stop-WithMessage "ServiceAccount is required when supplied.  Valid values: $choiceList"
        }

        foreach ($choice in $choices) {
            if ($choice.Equals($ServiceAccount, [StringComparison]::OrdinalIgnoreCase)) {
                return $choice
            }
        }

        Stop-WithMessage "Unknown service account choice '$ServiceAccount'.  Valid values: $choiceList"
    }

    if ((Test-ParameterProvided -Name "CustomServiceAccountName") -or (Test-ParameterProvided -Name "CustomServiceAccountPassword")) {
        return "Custom"
    }

    while ($true) {
        $candidate = Read-TextValue -Prompt ("Service account.  Valid values: " + $choiceList) -DefaultValue "VirtualAccount"
        foreach ($choice in $choices) {
            if ($choice.Equals($candidate, [StringComparison]::OrdinalIgnoreCase)) {
                return $choice
            }
        }

        Write-WarnLine "Unknown service account choice '$candidate'.  Valid values: $choiceList"
    }
}

function Get-ServiceAccountConfiguration {
    $choice = Resolve-ServiceAccountChoice
    if ($choice -eq "VirtualAccount") {
        $accountName = "NT SERVICE\" + $script:ServiceName
        return [pscustomobject]@{
            Choice = $choice
            AccountName = $accountName
            ScObjectName = $accountName
            AclPrincipal = $accountName
            Password = $null
            RequiresPassword = $false
        }
    }

    if ($choice -eq "LocalService") {
        return [pscustomobject]@{
            Choice = $choice
            AccountName = "NT AUTHORITY\LOCAL SERVICE"
            ScObjectName = "NT AUTHORITY\LocalService"
            AclPrincipal = "NT AUTHORITY\LOCAL SERVICE"
            Password = $null
            RequiresPassword = $false
        }
    }

    if (Test-ParameterProvided -Name "CustomServiceAccountName") {
        if ([string]::IsNullOrWhiteSpace($CustomServiceAccountName)) {
            Stop-WithMessage "CustomServiceAccountName is required when ServiceAccount is Custom."
        }

        $customAccountName = $CustomServiceAccountName
    }
    else {
        $customAccountName = Read-TextValue -Prompt "Custom service account name, for example DOMAIN\viegard-satellite"
    }

    $customPassword = $null
    if (Test-ParameterProvided -Name "CustomServiceAccountPassword") {
        if ($null -eq $CustomServiceAccountPassword -or -not (Test-SecureStringHasValue -SecureValue $CustomServiceAccountPassword)) {
            Stop-WithMessage "CustomServiceAccountPassword is required when ServiceAccount is Custom."
        }

        $customPassword = $CustomServiceAccountPassword
    }
    else {
        while ($true) {
            $customPassword = Read-Host -Prompt "Custom service account password" -AsSecureString
            if (Test-SecureStringHasValue -SecureValue $customPassword) {
                break
            }

            Write-WarnLine "Custom service account password is required."
        }
    }

    return [pscustomobject]@{
        Choice = $choice
        AccountName = $customAccountName
        ScObjectName = $customAccountName
        AclPrincipal = $customAccountName
        Password = $customPassword
        RequiresPassword = $true
    }
}

function Read-Confirmation {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt
    )

    if ($Yes.IsPresent) {
        return $true
    }

    $reply = Read-Host -Prompt ($Prompt + " [y/N]")
    if ([string]::IsNullOrWhiteSpace($reply)) {
        return $false
    }

    $normalizedReply = $reply.Trim().ToLowerInvariant()
    return ($normalizedReply -eq "y" -or $normalizedReply -eq "yes")
}

function Test-Administrator {
    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-CommandAvailable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $commandInfo = Get-Command -Name $Name -ErrorAction SilentlyContinue
    return ($null -ne $commandInfo)
}

function Test-Dotnet10Sdk {
    if (-not (Test-CommandAvailable -Name "dotnet")) {
        return $false
    }

    $sdkLines = & dotnet --list-sdks 2>$null
    if ($LASTEXITCODE -ne 0) {
        return $false
    }

    foreach ($sdkLine in $sdkLines) {
        if ($sdkLine -like "10.*") {
            return $true
        }
    }

    return $false
}

function ConvertTo-PlainText {
    param(
        [Parameter(Mandatory = $true)]
        [securestring]$SecureValue
    )

    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureValue)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-SecureStringHasValue {
    param(
        [Parameter(Mandatory = $true)]
        [securestring]$SecureValue
    )

    $plainValue = ConvertTo-PlainText -SecureValue $SecureValue
    try {
        return (-not [string]::IsNullOrEmpty($plainValue))
    }
    finally {
        $plainValue = $null
    }
}

function ConvertTo-Crlf {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    $normalized = $Content -replace "`r`n", "`n"
    $normalized = $normalized -replace "`r", "`n"
    $lines = $normalized.Split([string[]]@("`n"), [System.StringSplitOptions]::None)
    $normalized = $lines -join "`r`n"
    if (-not $normalized.EndsWith("`r`n")) {
        $normalized = $normalized + "`r`n"
    }

    return $normalized
}

function New-Directory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (Test-Path -LiteralPath $Path -PathType Container) {
        return
    }

    if (Test-Path -LiteralPath $Path) {
        Stop-WithMessage "Path exists but is not a directory: $Path"
    }

    New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Write-TextFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    $parentPath = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parentPath)) {
        New-Directory -Path $parentPath
    }

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, (ConvertTo-Crlf -Content $Content), $encoding)
}

function Write-SecretFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [securestring]$Secret
    )

    if (Test-Path -LiteralPath $Path) {
        Write-InfoLine "Secret $script:DatabasePasswordSecretName already exists; keeping it."
        return
    }

    $parentPath = Split-Path -Parent $Path
    New-Directory -Path $parentPath

    $plainSecret = ConvertTo-PlainText -SecureValue $Secret
    try {
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($Path, $plainSecret, $encoding)
        Write-InfoLine "Created local database password secret file."
    }
    finally {
        $plainSecret = $null
    }
}

function Read-TextValue {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt,

        [string]$DefaultValue,

        [bool]$Required = $true
    )

    while ($true) {
        if ([string]::IsNullOrWhiteSpace($DefaultValue)) {
            $rawValue = Read-Host -Prompt $Prompt
        }
        else {
            $rawValue = Read-Host -Prompt ($Prompt + " [" + $DefaultValue + "]")
        }

        if ([string]::IsNullOrWhiteSpace($rawValue)) {
            $candidate = $DefaultValue
        }
        else {
            $candidate = $rawValue.Trim()
        }

        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            return $candidate
        }

        if ($Required) {
            Write-WarnLine ($Prompt + " is required.")
        }
        else {
            return ""
        }
    }
}

function Read-PortValue {
    param(
        [int]$DefaultValue = 5432
    )

    while ($true) {
        $rawValue = Read-Host -Prompt ("PostgreSQL port [" + $DefaultValue + "]")
        if ([string]::IsNullOrWhiteSpace($rawValue)) {
            return $DefaultValue
        }

        $parsedPort = 0
        if ([int]::TryParse($rawValue.Trim(), [ref]$parsedPort) -and $parsedPort -ge 1 -and $parsedPort -le 65535) {
            return $parsedPort
        }

        Write-WarnLine "Enter a TCP port in the range 1-65535."
    }
}

function Test-MDaemonRoot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }

    $logsPath = Join-Path $Path "Logs"
    return (Test-Path -LiteralPath $logsPath -PathType Container)
}

function Get-MDaemonRootValue {
    if (Test-ParameterProvided -Name "MDaemonRoot") {
        if (Test-MDaemonRoot -Path $MDaemonRoot) {
            return (Resolve-Path -LiteralPath $MDaemonRoot).ProviderPath
        }

        Stop-WithMessage "MDaemonRoot must exist and contain a Logs subfolder: $MDaemonRoot"
    }

    while ($true) {
        $candidate = Read-TextValue -Prompt "MDaemon root folder" -DefaultValue "C:\MDaemon"
        if (Test-MDaemonRoot -Path $candidate) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }

        Write-WarnLine "The MDaemon root folder must exist and contain a Logs subfolder."
    }
}

function Get-LogDirectoryValue {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath
    )

    if (Test-ParameterProvided -Name "LogDirectory") {
        if (Test-Path -LiteralPath $LogDirectory -PathType Container) {
            return (Resolve-Path -LiteralPath $LogDirectory).ProviderPath
        }

        Stop-WithMessage "LogDirectory must exist: $LogDirectory"
    }

    $defaultLogPath = Join-Path $RootPath "Logs"
    while ($true) {
        $candidate = Read-TextValue -Prompt "MDaemon log directory" -DefaultValue $defaultLogPath
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }

        Write-WarnLine "The MDaemon log directory must exist."
    }
}

function Test-LogDirectoryReadable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    try {
        Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Select-Object -First 1 | Out-Null
        return $true
    }
    catch {
        return $false
    }
}

function Test-SafeSchemaName {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Schema
    )

    if ([string]::IsNullOrWhiteSpace($Schema)) {
        return $false
    }

    if ($Schema.Length -gt 63) {
        return $false
    }

    return [regex]::IsMatch($Schema, "^[a-z][a-z0-9_]*$")
}

function Get-SchemaValue {
    if (Test-ParameterProvided -Name "PostgresSchema") {
        if (Test-SafeSchemaName -Schema $PostgresSchema) {
            return $PostgresSchema
        }

        Stop-WithMessage "PostgresSchema must match ^[a-z][a-z0-9_]*$ and be at most 63 characters."
    }

    while ($true) {
        $candidate = Read-TextValue -Prompt "PostgreSQL schema" -DefaultValue "viegard"
        if (Test-SafeSchemaName -Schema $candidate) {
            return $candidate
        }

        Write-WarnLine "The schema must match ^[a-z][a-z0-9_]*$ and be at most 63 characters."
    }
}

function Get-DefaultHostUpgradeTarget {
    if ([string]::IsNullOrWhiteSpace($env:COMPUTERNAME)) {
        return "windows-satellite"
    }

    $candidate = $env:COMPUTERNAME.Trim().ToLowerInvariant()
    if ((Test-HostUpgradeTarget -Target $candidate) -and (-not $candidate.Equals("vm", [StringComparison]::Ordinal))) {
        return $candidate
    }

    return "windows-satellite"
}

function Test-HostUpgradeTarget {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Target
    )

    if ([string]::IsNullOrWhiteSpace($Target)) {
        return $false
    }

    if ($Target.Length -gt 64) {
        return $false
    }

    for ($index = 0; $index -lt $Target.Length; $index++) {
        $character = $Target[$index]
        if (($character -ge [char]'a' -and $character -le [char]'z') `
            -or ($character -ge [char]'0' -and $character -le [char]'9') `
            -or $character -eq [char]'-' `
            -or $character -eq [char]'_') {
            continue
        }

        return $false
    }

    return $true
}

function Get-HostUpgradeTargetValue {
    if (Test-ParameterProvided -Name "HostUpgradeTarget") {
        $candidate = $HostUpgradeTarget.Trim()
        if ((Test-HostUpgradeTarget -Target $candidate) -and (-not $candidate.Equals("vm", [StringComparison]::Ordinal))) {
            return $candidate
        }

        Stop-WithMessage "HostUpgradeTarget must use only lowercase letters, digits, dash, and underscore, must be 1-64 characters, and must not be vm."
    }

    $defaultTarget = Get-DefaultHostUpgradeTarget
    if ($Yes.IsPresent) {
        return $defaultTarget
    }

    while ($true) {
        $candidate = Read-TextValue -Prompt "Admin UI upgrade target for this satellite" -DefaultValue $defaultTarget
        if ((Test-HostUpgradeTarget -Target $candidate) -and (-not $candidate.Equals("vm", [StringComparison]::Ordinal))) {
            return $candidate
        }

        Write-WarnLine "The upgrade target must use only lowercase letters, digits, dash, and underscore, must be 1-64 characters, and must not be vm."
    }
}

function Get-HostUpgradeStateDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Target
    )

    $normalizedTarget = $Target.Trim()
    if (-not (Test-HostUpgradeTarget -Target $normalizedTarget)) {
        Stop-WithMessage "Host upgrade state directory cannot be resolved because the target is invalid: $Target"
    }

    $programDataRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    return [System.IO.Path]::Combine($programDataRoot, $script:HostUpgradeStateRootName, $normalizedTarget)
}

function Read-SecureValue {
    while ($true) {
        $secureValue = Read-Host -Prompt "PostgreSQL password" -AsSecureString
        if (Test-SecureStringHasValue -SecureValue $secureValue) {
            return $secureValue
        }

        Write-WarnLine "PostgreSQL password is required."
    }
}

function Get-ValidLogKinds {
    return @("SmtpIn", "SmtpOut", "Imap", "Pop3", "Screening", "DynamicScreening")
}

function ConvertTo-LogKindList {
    param(
        [string[]]$Kinds
    )

    $validKinds = Get-ValidLogKinds
    if ($null -eq $Kinds -or $Kinds.Count -eq 0) {
        return $validKinds
    }

    $selectedKinds = @()
    foreach ($entry in $Kinds) {
        if ([string]::IsNullOrWhiteSpace($entry)) {
            continue
        }

        $parts = $entry.Split(",")
        foreach ($part in $parts) {
            $trimmedPart = $part.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmedPart)) {
                continue
            }

            if ($trimmedPart.Equals("all", [StringComparison]::OrdinalIgnoreCase)) {
                return $validKinds
            }

            $canonicalKind = $null
            foreach ($validKind in $validKinds) {
                if ($validKind.Equals($trimmedPart, [StringComparison]::OrdinalIgnoreCase)) {
                    $canonicalKind = $validKind
                    break
                }
            }

            if ($null -eq $canonicalKind) {
                Stop-WithMessage ("Unknown MDaemon log kind '" + $trimmedPart + "'.  Valid values: " + ($validKinds -join ", "))
            }

            $alreadySelected = $false
            foreach ($selectedKind in $selectedKinds) {
                if ($selectedKind.Equals($canonicalKind, [StringComparison]::OrdinalIgnoreCase)) {
                    $alreadySelected = $true
                    break
                }
            }

            if (-not $alreadySelected) {
                $selectedKinds += $canonicalKind
            }
        }
    }

    if ($selectedKinds.Count -eq 0) {
        Stop-WithMessage "At least one MDaemon log kind must be enabled."
    }

    return $selectedKinds
}

function Read-LogKindsValue {
    $validKinds = Get-ValidLogKinds
    if (Test-ParameterProvided -Name "MDaemonLogKinds") {
        return ConvertTo-LogKindList -Kinds $MDaemonLogKinds
    }

    while ($true) {
        $prompt = "MDaemon log kinds to enable, comma-separated.  Valid: " + ($validKinds -join ", ") + ".  Use all for every supported kind [all]"
        $rawValue = Read-Host -Prompt $prompt
        if ([string]::IsNullOrWhiteSpace($rawValue)) {
            return $validKinds
        }

        return ConvertTo-LogKindList -Kinds @($rawValue)
    }
}

function Get-MDaemonProfileSettings {
    $rootPath = Get-MDaemonRootValue
    $logPath = Get-LogDirectoryValue -RootPath $rootPath
    $enabledLogKinds = Read-LogKindsValue

    if (-not (Test-LogDirectoryReadable -Path $logPath)) {
        Stop-WithMessage "The MDaemon log directory exists but is not readable: $logPath"
    }

    return [pscustomobject]@{
        MDaemonRoot = $rootPath
        LogDirectory = $logPath
        MDaemonLogKinds = $enabledLogKinds
        ReadPaths = @($logPath)
    }
}

function Get-MDaemonProfileSettingsFromConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Configuration
    )

    $logPath = [string]$Configuration.Viegard.Sources.MDaemon.LogDirectory
    $enabledLogKinds = @()
    foreach ($fileEntry in $Configuration.Viegard.Sources.MDaemon.Files) {
        $enabledLogKinds += [string]$fileEntry.LogKind
    }

    return [pscustomobject]@{
        MDaemonRoot = ""
        LogDirectory = $logPath
        MDaemonLogKinds = $enabledLogKinds
        ReadPaths = @($logPath)
    }
}

function Get-MDaemonFileEntries {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Kinds
    )

    $entries = @()
    foreach ($kind in $Kinds) {
        if ($kind -eq "SmtpIn") {
            $entries += [ordered]@{ Pattern = "MDaemon-*-SMTP-(in).log"; LogKind = "SmtpIn" }
        }
        elseif ($kind -eq "SmtpOut") {
            $entries += [ordered]@{ Pattern = "MDaemon-*-SMTP-(out).log"; LogKind = "SmtpOut" }
        }
        elseif ($kind -eq "Imap") {
            $entries += [ordered]@{ Pattern = "MDaemon-*-IMAP.log"; LogKind = "Imap" }
        }
        elseif ($kind -eq "Pop3") {
            $entries += [ordered]@{ Pattern = "MDaemon-*-POP3.log"; LogKind = "Pop3" }
        }
        elseif ($kind -eq "Screening") {
            $entries += [ordered]@{ Pattern = "MDaemon-*-Screening.log"; LogKind = "Screening" }
        }
        elseif ($kind -eq "DynamicScreening") {
            $entries += [ordered]@{ Pattern = "DynScrn-*.log"; LogKind = "DynamicScreening" }
        }
        else {
            Stop-WithMessage "Unsupported MDaemon log kind reached configuration generation: $kind"
        }
    }

    return $entries
}

function New-MDaemonSourcesConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$ProfileSettings
    )

    $fileEntries = Get-MDaemonFileEntries -Kinds $ProfileSettings.MDaemonLogKinds
    return [ordered]@{
        Imap = [ordered]@{
            Accounts = @()
        }
        Syslog = [ordered]@{
            Enabled = $false
        }
        MDaemon = [ordered]@{
            Enabled = $true
            LogDirectory = $ProfileSettings.LogDirectory
            Files = @($fileEntries)
            PollInterval = "00:00:05"
            IncludeNoise = $false
            IngestExistingOnFirstRun = $false
        }
    }
}

function Test-TcpConnect {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ServerName,

        [Parameter(Mandatory = $true)]
        [int]$PortNumber,

        [int]$TimeoutMilliseconds = 3000
    )

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $asyncResult = $client.BeginConnect($ServerName, $PortNumber, $null, $null)
        $connected = $asyncResult.AsyncWaitHandle.WaitOne($TimeoutMilliseconds, $false)
        if (-not $connected) {
            return $false
        }

        $client.EndConnect($asyncResult)
        return $true
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

function Get-ServiceRecord {
    $filterText = "Name='" + $script:ServiceName + "'"
    return Get-CimInstance -ClassName Win32_Service -Filter $filterText -ErrorAction SilentlyContinue
}

function Get-ServiceExecutablePath {
    param(
        [string]$PathName
    )

    if ([string]::IsNullOrWhiteSpace($PathName)) {
        return $null
    }

    $trimmedPath = $PathName.Trim()
    if ($trimmedPath.StartsWith('"')) {
        $closingQuoteIndex = $trimmedPath.IndexOf('"', 1)
        if ($closingQuoteIndex -gt 1) {
            return $trimmedPath.Substring(1, $closingQuoteIndex - 1)
        }
    }

    # Unquoted registrations must not be split at the first space: paths under
    # directories such as Program Files contain spaces.  Take everything
    # through the executable extension instead.
    $exeIndex = $trimmedPath.IndexOf(".exe", [System.StringComparison]::OrdinalIgnoreCase)
    if ($exeIndex -gt 0) {
        return $trimmedPath.Substring(0, $exeIndex + 4)
    }

    $spaceIndex = $trimmedPath.IndexOf(' ')
    if ($spaceIndex -gt 0) {
        return $trimmedPath.Substring(0, $spaceIndex)
    }

    return $trimmedPath
}

function Get-InstallDirFromService {
    $serviceRecord = Get-ServiceRecord
    if ($null -eq $serviceRecord) {
        return $null
    }

    $executablePath = Get-ServiceExecutablePath -PathName $serviceRecord.PathName
    if ([string]::IsNullOrWhiteSpace($executablePath)) {
        return $null
    }

    $appDirectory = Split-Path -Parent $executablePath
    if ([string]::IsNullOrWhiteSpace($appDirectory)) {
        return $null
    }

    $appDirectoryName = Split-Path -Leaf $appDirectory
    if ($appDirectoryName.Equals("app", [StringComparison]::OrdinalIgnoreCase)) {
        return (Split-Path -Parent $appDirectory)
    }

    return $appDirectory
}

function Get-EffectiveInstallDir {
    if (Test-ParameterProvided -Name "InstallDir") {
        return $InstallDir
    }

    $serviceInstallDir = Get-InstallDirFromService
    if (-not [string]::IsNullOrWhiteSpace($serviceInstallDir)) {
        return $serviceInstallDir
    }

    return (Join-Path $script:DefaultInstallRoot $script:ClientProfile.Name)
}

function Get-ManagedRepositoryRoot {
    if (Test-ParameterProvided -Name "RepoDir") {
        return [System.IO.Path]::GetFullPath($RepoDir)
    }

    return Join-Path $script:DefaultInstallRoot "repo"
}

function Get-BootstrapRepositoryRoot {
    # The running script may be a copy inside a clone (the bootstrap case,
    # before the managed clone exists).  Only the fixed deploy\windows offset
    # is accepted; the resolver never walks further up the directory tree, so
    # a .git directory planted in an ancestor cannot redirect it.
    $candidate = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    if (Test-Path -LiteralPath (Join-Path $candidate ".git") -PathType Container) {
        return $candidate
    }

    return $null
}

function Get-RepositoryRoot {
    $managedRoot = Get-ManagedRepositoryRoot
    if (Test-Path -LiteralPath (Join-Path $managedRoot ".git") -PathType Container) {
        return $managedRoot
    }

    $bootstrapRoot = Get-BootstrapRepositoryRoot
    if ($null -ne $bootstrapRoot) {
        return $bootstrapRoot
    }

    Stop-WithMessage ("No managed clone exists at " + $managedRoot + " and the running script is not inside a git clone.  Run install or upgrade to create the managed clone.")
}

function Initialize-ManagedRepository {
    $managedRoot = Get-ManagedRepositoryRoot
    if (Test-Path -LiteralPath (Join-Path $managedRoot ".git") -PathType Container) {
        Set-GitSafeDirectory -RepositoryRoot $managedRoot
        return $managedRoot
    }

    $bootstrapRoot = Get-BootstrapRepositoryRoot
    $cloneSourceUrl = $null
    if (Test-ParameterProvided -Name "CloneUrl") {
        $cloneSourceUrl = $CloneUrl
    }
    elseif ($null -ne $bootstrapRoot) {
        $urlLines = @(Get-GitOutput -RepositoryRoot $bootstrapRoot -ArgumentList @("config", "--get", "remote.origin.url"))
        if ($urlLines.Count -gt 0) {
            $cloneSourceUrl = [string]$urlLines[0]
        }
    }

    if ([string]::IsNullOrWhiteSpace($cloneSourceUrl)) {
        Stop-WithMessage "Could not determine the repository URL for the managed clone.  Re-run with -CloneUrl."
    }

    $cloneBranch = $null
    if ($null -ne $bootstrapRoot) {
        $branchLines = @(Get-GitOutput -RepositoryRoot $bootstrapRoot -ArgumentList @("rev-parse", "--abbrev-ref", "HEAD"))
        if ($branchLines.Count -gt 0 -and $branchLines[0] -ne "HEAD") {
            $cloneBranch = [string]$branchLines[0]
        }
    }

    if ([string]::IsNullOrWhiteSpace($cloneBranch)) {
        $cloneBranch = "dev"
    }

    Write-InfoLine ("Creating the managed clone: " + $cloneSourceUrl + " (branch " + $cloneBranch + ") -> " + $managedRoot + " ...")
    New-Directory -Path (Split-Path -Path $managedRoot -Parent)
    & git clone --branch $cloneBranch $cloneSourceUrl $managedRoot
    if ($LASTEXITCODE -ne 0) {
        Stop-WithMessage "git clone failed for $cloneSourceUrl."
    }

    Set-GitSafeDirectory -RepositoryRoot $managedRoot
    Write-InfoLine ("Created the managed clone at " + $managedRoot + ".")
    return $managedRoot
}

function Get-SatelliteScriptPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    # Always reference the copy inside the repository root so the scheduled
    # task and the upgrade agent follow the managed clone, not whichever
    # copy of the script happens to be executing.
    return [System.IO.Path]::GetFullPath((Join-Path $RepositoryRoot "deploy\windows\viegard-satellite.ps1"))
}

function Get-GitOutput {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList
    )

    Push-Location $RepositoryRoot
    try {
        $outputLines = & git @ArgumentList 2>&1
        if ($LASTEXITCODE -ne 0) {
            Stop-WithMessage ("git " + ($ArgumentList -join " ") + " failed: " + ($outputLines -join " "))
        }

        return $outputLines
    }
    finally {
        Pop-Location
    }
}

function Test-SignedUpdatesRequired {
    # The UI-driven upgrade fallback launches the script without flags, so the
    # presence of the default allowed-signers file also turns verification on.
    # Without it, an operator's intent would be lost on that launch path.
    if ($RequireSigned.IsPresent) {
        return $true
    }

    return (Test-Path -LiteralPath (Join-Path $script:DefaultInstallRoot "allowed_signers") -PathType Leaf)
}
function Test-AdministratorOnlyWritable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    # A trust anchor that a non-administrator can rewrite defeats signature
    # verification, so only SYSTEM, Administrators, and TrustedInstaller may
    # own or modify the allowed-signers file.
    $trustedSids = @(
        "S-1-5-18",
        "S-1-5-32-544",
        "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
    )
    $acl = Get-Acl -LiteralPath $Path
    $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $ownerSid) {
        return $false
    }

    $writeRights = [System.Security.AccessControl.FileSystemRights]::WriteData -bor
        [System.Security.AccessControl.FileSystemRights]::AppendData -bor
        [System.Security.AccessControl.FileSystemRights]::Delete -bor
        [System.Security.AccessControl.FileSystemRights]::ChangePermissions -bor
        [System.Security.AccessControl.FileSystemRights]::TakeOwnership
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) {
            continue
        }

        if (($rule.FileSystemRights -band $writeRights) -eq 0) {
            continue
        }

        $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($trustedSids -notcontains $ruleSid) {
            return $false
        }
    }

    return $true
}

function Get-UpdateTargetCommit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    # Returns the commit to deploy and, when -Pin names a tag, the tag name.
    $result = [pscustomobject]@{ Commit = $null; Tag = $null }
    if (-not [string]::IsNullOrWhiteSpace($Pin)) {
        if ($Pin -notmatch '^[A-Za-z0-9_/+][A-Za-z0-9._/+-]*$') {
            Stop-WithMessage "-Pin must be a commit SHA or tag name (letters, digits, . _ / + - only; no leading dash)."
        }

        Push-Location $RepositoryRoot
        try {
            & git rev-parse --verify --quiet ("refs/tags/" + $Pin) 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $result.Tag = $Pin
                $commitLines = @(& git rev-parse --verify --quiet ("refs/tags/" + $Pin + "^{commit}") 2>&1)
            }
            else {
                $commitLines = @(& git rev-parse --verify --quiet ($Pin + "^{commit}") 2>&1)
            }

            if ($LASTEXITCODE -ne 0 -or $commitLines.Count -eq 0) {
                Stop-WithMessage ("-Pin '" + $Pin + "' is not a known commit or tag in the clone (is it fetched from origin?).")
            }

            $result.Commit = [string]$commitLines[0]
        }
        finally {
            Pop-Location
        }

        return $result
    }

    Push-Location $RepositoryRoot
    try {
        & git symbolic-ref --quiet HEAD 2>&1 | Out-Null
        $onBranch = ($LASTEXITCODE -eq 0)
    }
    finally {
        Pop-Location
    }

    if (-not $onBranch) {
        Stop-WithMessage "The clone is on a detached HEAD (a previous -Pin).  Run -Pin again, or switch the clone back to a tracking branch (git switch dev in the clone) to follow the branch."
    }

    $upstreamOutput = @(Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("rev-parse", "@{u}"))
    if ($upstreamOutput.Count -eq 0) {
        Stop-WithMessage "The clone has no upstream branch.  Switch it to a tracking branch (for example git switch dev) or pass -Pin."
    }

    $result.Commit = [string]$upstreamOutput[0]
    return $result
}

function Confirm-UpdateSignature {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [pscustomobject]$Target
    )

    if (-not (Test-SignedUpdatesRequired)) {
        Write-WarnLine "UNVERIFIED UPDATE: signature verification was not requested, so this build trusts whatever the remote served.  Use -RequireSigned (see docs\satellite-windows.md, Signed updates)."
        return
    }

    $signersFile = $AllowedSignersFile
    if ([string]::IsNullOrWhiteSpace($signersFile)) {
        $signersFile = Join-Path $script:DefaultInstallRoot "allowed_signers"
    }

    if (-not (Test-Path -LiteralPath $signersFile -PathType Leaf)) {
        Stop-WithMessage ("-RequireSigned needs the allowed-signers file " + $signersFile + "; refusing to build.")
    }

    if (-not (Test-AdministratorOnlyWritable -Path $signersFile)) {
        Stop-WithMessage ($signersFile + " must be owned by an administrator account and writable only by SYSTEM and Administrators; refusing to build.")
    }

    $sshKeygen = Get-Command -Name "ssh-keygen" -ErrorAction SilentlyContinue
    if ($null -eq $sshKeygen) {
        Stop-WithMessage "-RequireSigned needs ssh-keygen (the Windows OpenSSH client feature) and git 2.34 or later; refusing to build."
    }

    $verb = "verify-commit"
    $object = $Target.Commit
    if (-not [string]::IsNullOrWhiteSpace($Target.Tag)) {
        $tagType = (@(Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("cat-file", "-t", ("refs/tags/" + $Target.Tag))))[0]
        if ($tagType -eq "tag") {
            $verb = "verify-tag"
            $object = "refs/tags/" + $Target.Tag
        }
    }

    # -c on the command line outranks any gpg.* value in the clone's own config.
    $verifyArguments = @(
        "-c", "gpg.format=ssh",
        "-c", ("gpg.ssh.program=" + ($sshKeygen.Source -replace "\\", "/")),
        "-c", ("gpg.ssh.allowedSignersFile=" + ($signersFile -replace "\\", "/")),
        $verb,
        $object
    )
    Push-Location $RepositoryRoot
    try {
        $verifyOutput = @(& git @verifyArguments 2>&1)
        $verifyExit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }

    foreach ($verifyLine in $verifyOutput) {
        [Console]::Out.WriteLine("  " + [string]$verifyLine)
    }

    if ($verifyExit -ne 0) {
        Stop-WithMessage ("Signature verification FAILED for " + (Get-ShortCommit -Commit $Target.Commit) + " (" + $verb + "); refusing to build.  The working tree was not changed.")
    }

    Write-InfoLine ("Signature verified (" + $verb + ") for " + (Get-ShortCommit -Commit $Target.Commit) + ".")
}

function Move-ToVerifiedTarget {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    # Nothing is checked out until verification passes, so an unsigned or
    # tampered commit is never in the working tree at publish time.
    $target = Get-UpdateTargetCommit -RepositoryRoot $RepositoryRoot
    Confirm-UpdateSignature -RepositoryRoot $RepositoryRoot -Target $target

    $headCommit = (@(Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]
    if ($headCommit -ne $target.Commit) {
        Push-Location $RepositoryRoot
        try {
            $incomingLines = @(& git log --oneline ($headCommit + ".." + $target.Commit) 2>&1)
        }
        finally {
            Pop-Location
        }

        if ($LASTEXITCODE -eq 0 -and $incomingLines.Count -gt 0) {
            Write-InfoLine "Incoming commits:"
            foreach ($line in $incomingLines) {
                [Console]::Out.WriteLine("  " + [string]$line)
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Pin)) {
        Write-InfoLine ("Pinned to " + (Get-ShortCommit -Commit $target.Commit) + "; the clone will be on a detached HEAD.")
        Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("switch", "--detach", $target.Commit) | Out-Null
    }
    else {
        Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("merge", "--ff-only", $target.Commit) | Out-Null
    }

    $newHead = (@(Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]
    if ((Test-SignedUpdatesRequired) -and $newHead -ne $target.Commit) {
        Stop-WithMessage ("HEAD is not at the verified commit " + (Get-ShortCommit -Commit $target.Commit) + " (local commits ahead of upstream?); refusing to build.")
    }

    return $target.Commit
}

function Set-GitSafeDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    # Git refuses to operate on a repository owned by a different user unless
    # the path is whitelisted ("dubious ownership").  The satellite service
    # account and the SYSTEM auto-upgrade task both read this clone, which is
    # typically owned by the administrator who created it, so whitelist it in
    # the system-level git configuration that every account reads.
    $normalizedRoot = ([System.IO.Path]::GetFullPath($RepositoryRoot)).TrimEnd("\").Replace("\", "/")
    $existingEntries = @(& git config --system --get-all safe.directory 2>&1)
    if ($LASTEXITCODE -eq 0) {
        foreach ($entry in $existingEntries) {
            $entryText = [string]$entry
            if ($entryText -eq "*" -or $entryText.TrimEnd("/").Equals($normalizedRoot, [StringComparison]::OrdinalIgnoreCase)) {
                return
            }
        }
    }

    & git config --system --add safe.directory $normalizedRoot 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Stop-WithMessage "Failed to add $normalizedRoot to git's system-level safe.directory configuration."
    }

    Write-InfoLine ("Whitelisted " + $normalizedRoot + " in git's system-level safe.directory configuration.")
}

function Get-ShortCommit {
    param(
        [string]$Commit
    )

    if ([string]::IsNullOrWhiteSpace($Commit)) {
        return "unknown"
    }

    if ($Commit.Length -le 9) {
        return $Commit
    }

    return $Commit.Substring(0, 9)
}

function Get-DeployedCommitPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppDirectory
    )

    $markerPath = Join-Path $AppDirectory $script:DeployedCommitFileName
    return [System.IO.Path]::GetFullPath($markerPath)
}

function Get-DeployedCommitMarker {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppDirectory
    )

    $markerPath = Get-DeployedCommitPath -AppDirectory $AppDirectory
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
        return $null
    }

    try {
        return ([System.IO.File]::ReadAllText($markerPath)).Trim()
    }
    catch {
        Write-WarnLine "Could not read deployed commit marker: $markerPath"
        return $null
    }
}

function Get-DeployedCommitLabel {
    param(
        [string]$Commit
    )

    if ([string]::IsNullOrWhiteSpace($Commit)) {
        return "unknown - predates commit tracking"
    }

    return (Get-ShortCommit -Commit $Commit)
}

function Write-DeployedCommitMarker {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [string]$AppDirectory
    )

    $headCommit = (@(Get-GitOutput -RepositoryRoot $RepositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]
    $markerPath = Get-DeployedCommitPath -AppDirectory $AppDirectory
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($markerPath, ($headCommit + [Environment]::NewLine), $encoding)
    Write-InfoLine ("Recorded deployed commit " + (Get-ShortCommit -Commit $headCommit) + " in " + $markerPath + ".")
}

function Register-EventLogSource {
    # The Windows Service host logs Warning and above to the Application
    # event log using the application name as the source.  Without a
    # registered source every log write throws, and that secondary failure
    # can stop the host while hiding the original error.  Registration
    # requires elevation; install and upgrade already run elevated.
    $sourceName = "Viegard.PipelineHost"
    try {
        if ([System.Diagnostics.EventLog]::SourceExists($sourceName)) {
            return
        }
    }
    catch [System.Security.SecurityException] {
        # SourceExists probes every log including Security.  Fall through to
        # creation, which reports a clear error itself if something is wrong.
    }

    try {
        New-EventLog -LogName Application -Source $sourceName -ErrorAction Stop
        Write-InfoLine "Registered Windows event log source '$sourceName'."
    }
    catch {
        Write-WarnLine ("Could not register event log source '" + $sourceName + "': " + $_.Exception.Message)
    }
}

function Invoke-PipelinePublish {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [string]$AppDirectory,

        [bool]$PreserveConfiguration = $false
    )

    Register-EventLogSource
    New-Directory -Path $AppDirectory
    $configurationPath = Join-Path $AppDirectory "appsettings.Production.json"
    $savedConfiguration = $null

    if ($PreserveConfiguration -and (Test-Path -LiteralPath $configurationPath)) {
        $savedConfiguration = [System.IO.File]::ReadAllText($configurationPath)
    }

    Write-InfoLine "Publishing Viegard.PipelineHost to $AppDirectory ..."
    Push-Location $RepositoryRoot
    try {
        & dotnet publish "src\Viegard.PipelineHost" -c Release -r win-x64 --self-contained -o $AppDirectory
        if ($LASTEXITCODE -ne 0) {
            Stop-WithMessage "dotnet publish failed."
        }
    }
    finally {
        Pop-Location
    }

    if ($PreserveConfiguration -and $null -ne $savedConfiguration) {
        Write-TextFile -Path $configurationPath -Content $savedConfiguration
        Write-InfoLine "Preserved existing appsettings.Production.json."
    }

    $exePath = Join-Path $AppDirectory "Viegard.PipelineHost.exe"
    if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
        Stop-WithMessage "Publish completed, but the service executable was not found: $exePath"
    }

    Write-DeployedCommitMarker -RepositoryRoot $RepositoryRoot -AppDirectory $AppDirectory
}

function New-SatelliteConfigurationJson {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$InstallerConfig
    )

    $sourcesConfiguration = & $script:ClientProfile.BuildSourcesConfiguration $InstallerConfig.ProfileSettings
    $configuration = [ordered]@{
        Logging = [ordered]@{
            LogLevel = [ordered]@{
                Default = "Information"
                "Microsoft.Hosting.Lifetime" = "Information"
                "Microsoft.EntityFrameworkCore" = "Warning"
            }
            EventLog = [ordered]@{
                LogLevel = [ordered]@{
                    Default = "Information"
                    "Microsoft.Hosting.Lifetime" = "Information"
                    "Viegard.PipelineHost.Workers.PipelineStartupService" = "Information"
                    "Microsoft.EntityFrameworkCore" = "Warning"
                }
            }
        }
        Viegard = [ordered]@{
            WindowsService = [ordered]@{
                ServiceName = $InstallerConfig.ServiceName
            }
            Host = [ordered]@{
                InstanceId = $InstallerConfig.InstanceId
                Roles = @("sources")
            }
            HostUpgradeAgent = [ordered]@{
                Target = $InstallerConfig.HostUpgradeTarget
                SatelliteScriptPath = $InstallerConfig.SatelliteScriptPath
                CloneRoot = $InstallerConfig.CloneRoot
                StateDirectory = $InstallerConfig.StateDirectory
                ClientName = $InstallerConfig.Client
                ScheduledTaskName = $InstallerConfig.AutoUpgradeTaskName
            }
            Secrets = [ordered]@{
                Provider = "file"
                Directory = $InstallerConfig.SecretsDirectory
            }
            Persistence = [ordered]@{
                Provider = "postgres"
            }
            Database = [ordered]@{
                Host = $InstallerConfig.PostgresHost
                Port = $InstallerConfig.PostgresPort
                Name = $InstallerConfig.PostgresDatabase
                Username = $InstallerConfig.PostgresUsername
                Schema = $InstallerConfig.PostgresSchema
                PasswordSecretName = $script:DatabasePasswordSecretName
                SslMode = $InstallerConfig.PostgresSslMode
                AutoMigrate = $false
                # Satellite database roles carry CONNECTION LIMIT 16; cap the
                # Npgsql pool well inside it, leaving headroom for the
                # LISTEN connection and transient opens.
                MaxPoolSize = 8
            }
            Sources = $sourcesConfiguration
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($InstallerConfig.PostgresRootCertificate)) {
        $configuration.Viegard.Database.RootCertificate = $InstallerConfig.PostgresRootCertificate
    }

    return ($configuration | ConvertTo-Json -Depth 20)
}

function Test-ConfigurationObject {
    param(
        [object]$Value
    )

    return ($null -ne $Value -and $Value -is [System.Management.Automation.PSCustomObject])
}

function Get-OrAddConfigurationSection {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Parent,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [ref]$Changed
    )

    $property = $Parent.PSObject.Properties[$Name]
    if ($null -eq $property) {
        $section = [pscustomobject][ordered]@{}
        Add-Member -InputObject $Parent -MemberType NoteProperty -Name $Name -Value $section
        $Changed.Value = $true
        return $section
    }

    if (Test-ConfigurationObject -Value $property.Value) {
        return $property.Value
    }

    Write-WarnLine "Configuration key '$Name' exists but is not an object; leaving it unchanged."
    return $null
}

function Add-MissingConfigurationValue {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Parent,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory = $true)]
        [ref]$Changed
    )

    if ($null -ne $Parent.PSObject.Properties[$Name]) {
        return
    }

    Add-Member -InputObject $Parent -MemberType NoteProperty -Name $Name -Value $Value
    $Changed.Value = $true
}

function New-HostUpgradeAgentConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    $target = Get-HostUpgradeTargetValue
    return [pscustomobject][ordered]@{
        Target = $target
        SatelliteScriptPath = Get-SatelliteScriptPath -RepositoryRoot $RepositoryRoot
        CloneRoot = $RepositoryRoot
        StateDirectory = Get-HostUpgradeStateDirectory -Target $target
        ClientName = $script:ClientProfile.Name
        ScheduledTaskName = Get-AutoUpgradeTaskName
    }
}

function Set-ManagedConfigurationValue {
    param(
        [Parameter(Mandatory = $true)]
        $Parent,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        $Value,

        [Parameter(Mandatory = $true)]
        [ref]$Changed
    )

    # Managed values are owned by the installer: unlike Add-MissingConfigurationValue,
    # an existing value that no longer matches is corrected, so satellites
    # follow the managed clone when it moves.
    $property = $Parent.PSObject.Properties[$Name]
    if ($null -eq $property) {
        Add-Member -InputObject $Parent -MemberType NoteProperty -Name $Name -Value $Value
        $Changed.Value = $true
        return
    }

    if (-not [string]::Equals([string]$property.Value, [string]$Value, [StringComparison]::OrdinalIgnoreCase)) {
        Write-InfoLine ("Repointing configuration value " + $Name + " from '" + [string]$property.Value + "' to '" + [string]$Value + "'.")
        $property.Value = $Value
        $Changed.Value = $true
    }
}

function Merge-SatelliteConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AppDirectory,

        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    $configurationPath = Join-Path $AppDirectory "appsettings.Production.json"
    if (-not (Test-Path -LiteralPath $configurationPath -PathType Leaf)) {
        Write-WarnLine "Cannot merge appsettings.Production.json because it was not found."
        return $false
    }

    try {
        $rawJson = [System.IO.File]::ReadAllText($configurationPath)
        $configuration = $rawJson | ConvertFrom-Json
    }
    catch {
        Write-WarnLine ("Cannot merge appsettings.Production.json because it could not be read: " + $_.Exception.Message)
        return $false
    }

    if (-not (Test-ConfigurationObject -Value $configuration)) {
        Write-WarnLine "Cannot merge appsettings.Production.json because the root JSON value is not an object."
        return $false
    }

    $changed = $false
    $viegardSection = Get-OrAddConfigurationSection -Parent $configuration -Name "Viegard" -Changed ([ref]$changed)
    if ($null -eq $viegardSection) {
        return $false
    }

    $databaseSection = Get-OrAddConfigurationSection -Parent $viegardSection -Name "Database" -Changed ([ref]$changed)
    if ($null -ne $databaseSection) {
        Add-MissingConfigurationValue -Parent $databaseSection -Name "MaxPoolSize" -Value 8 -Changed ([ref]$changed)
    }

    $agentProperty = $viegardSection.PSObject.Properties["HostUpgradeAgent"]
    if ($null -eq $agentProperty) {
        Add-Member -InputObject $viegardSection -MemberType NoteProperty -Name "HostUpgradeAgent" -Value (New-HostUpgradeAgentConfiguration -RepositoryRoot $RepositoryRoot)
        $changed = $true
    }
    elseif (Test-ConfigurationObject -Value $agentProperty.Value) {
        $configuredTarget = $null
        if ($null -eq $agentProperty.Value.PSObject.Properties["Target"]) {
            $configuredTarget = Get-HostUpgradeTargetValue
            Add-MissingConfigurationValue -Parent $agentProperty.Value -Name "Target" -Value $configuredTarget -Changed ([ref]$changed)
        }
        else {
            $configuredTarget = [string]$agentProperty.Value.Target
        }

        Set-ManagedConfigurationValue -Parent $agentProperty.Value -Name "SatelliteScriptPath" -Value (Get-SatelliteScriptPath -RepositoryRoot $RepositoryRoot) -Changed ([ref]$changed)
        Set-ManagedConfigurationValue -Parent $agentProperty.Value -Name "CloneRoot" -Value $RepositoryRoot -Changed ([ref]$changed)
        if (-not [string]::IsNullOrWhiteSpace($configuredTarget)) {
            Add-MissingConfigurationValue -Parent $agentProperty.Value -Name "StateDirectory" -Value (Get-HostUpgradeStateDirectory -Target $configuredTarget) -Changed ([ref]$changed)
        }

        Add-MissingConfigurationValue -Parent $agentProperty.Value -Name "ClientName" -Value $script:ClientProfile.Name -Changed ([ref]$changed)
        Add-MissingConfigurationValue -Parent $agentProperty.Value -Name "ScheduledTaskName" -Value (Get-AutoUpgradeTaskName) -Changed ([ref]$changed)
    }
    else {
        Write-WarnLine "Configuration key 'HostUpgradeAgent' exists but is not an object; leaving it unchanged."
    }

    if (-not $changed) {
        Write-InfoLine "appsettings.Production.json already contains the current satellite defaults."
        return $false
    }

    $json = $configuration | ConvertTo-Json -Depth 20
    Write-TextFile -Path $configurationPath -Content $json
    Write-InfoLine "Merged satellite defaults into appsettings.Production.json (missing keys added; managed paths corrected)."
    return $true
}

function Write-SatelliteConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$InstallerConfig
    )

    $configurationPath = Join-Path $InstallerConfig.AppDirectory "appsettings.Production.json"
    if ((Test-Path -LiteralPath $configurationPath) -and (-not $Force.IsPresent)) {
        if (-not (Read-Confirmation -Prompt "Replace existing appsettings.Production.json with the prompted values?")) {
            Write-InfoLine "Keeping existing appsettings.Production.json."
            return $false
        }
    }

    $json = New-SatelliteConfigurationJson -InstallerConfig $InstallerConfig
    Write-TextFile -Path $configurationPath -Content $json
    Write-InfoLine "Wrote appsettings.Production.json without storing the database password."
    return $true
}

function Invoke-Icacls {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList
    )

    & icacls.exe @ArgumentList | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Stop-WithMessage "icacls failed while applying filesystem permissions."
    }
}

function Set-InitialSecretsAcl {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SecretsDirectory
    )

    New-Directory -Path $SecretsDirectory
    Invoke-Icacls -ArgumentList @($SecretsDirectory, "/inheritance:r")
    Invoke-Icacls -ArgumentList @(
        $SecretsDirectory,
        "/grant:r",
        "*S-1-5-18:(OI)(CI)F",
        "*S-1-5-32-544:(OI)(CI)F"
    )
    Invoke-Icacls -ArgumentList @($SecretsDirectory, "/remove:g", "*S-1-5-32-545", "*S-1-5-11", "*S-1-1-0")
}

function Set-SecretsAcl {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SecretsDirectory,

        [Parameter(Mandatory = $true)]
        [string]$PasswordFile,

        [Parameter(Mandatory = $true)]
        [pscustomobject]$ServiceAccountConfig
    )

    $servicePrincipal = $ServiceAccountConfig.AclPrincipal
    Invoke-Icacls -ArgumentList @($SecretsDirectory, "/inheritance:r")
    Invoke-Icacls -ArgumentList @(
        $SecretsDirectory,
        "/grant:r",
        "*S-1-5-18:(OI)(CI)F",
        "*S-1-5-32-544:(OI)(CI)F",
        "${servicePrincipal}:(OI)(CI)RX"
    )
    Invoke-Icacls -ArgumentList @($SecretsDirectory, "/remove:g", "*S-1-5-32-545", "*S-1-5-11", "*S-1-1-0")

    Invoke-Icacls -ArgumentList @($PasswordFile, "/inheritance:r")
    Invoke-Icacls -ArgumentList @(
        $PasswordFile,
        "/grant:r",
        "*S-1-5-18:F",
        "*S-1-5-32-544:F",
        "${servicePrincipal}:R"
    )
    Invoke-Icacls -ArgumentList @($PasswordFile, "/remove:g", "*S-1-5-32-545", "*S-1-5-11", "*S-1-1-0")
    Write-InfoLine "Locked the secrets ACL to SYSTEM, Administrators, and the selected service account."
}

function Grant-ReadAccessToPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [pscustomobject]$ServiceAccountConfig
    )

    $servicePrincipal = $ServiceAccountConfig.AclPrincipal
    Invoke-Icacls -ArgumentList @($Path, "/grant", "${servicePrincipal}:(OI)(CI)RX")
    Write-InfoLine "Granted the selected service account read access to $Path."
}

function Get-ServiceAclPrincipal {
    $serviceRecord = Get-ServiceRecord
    if ($null -eq $serviceRecord -or [string]::IsNullOrWhiteSpace([string]$serviceRecord.StartName)) {
        return $null
    }

    $startName = [string]$serviceRecord.StartName
    if ($startName.Equals("LocalSystem", [StringComparison]::OrdinalIgnoreCase)) {
        return "NT AUTHORITY\SYSTEM"
    }

    if ($startName.Equals("LocalService", [StringComparison]::OrdinalIgnoreCase)) {
        return "NT AUTHORITY\LOCAL SERVICE"
    }

    if ($startName.Equals("NetworkService", [StringComparison]::OrdinalIgnoreCase)) {
        return "NT AUTHORITY\NETWORK SERVICE"
    }

    return $startName
}

function Set-HostUpgradeStateDirectoryAcl {
    param(
        [Parameter(Mandatory = $true)]
        [string]$StateDirectory,

        [pscustomobject]$ServiceAccountConfig
    )

    New-Directory -Path $StateDirectory
    if ($null -ne $ServiceAccountConfig) {
        $servicePrincipal = $ServiceAccountConfig.AclPrincipal
    }
    else {
        $servicePrincipal = Get-ServiceAclPrincipal
    }

    if ([string]::IsNullOrWhiteSpace($servicePrincipal)) {
        Write-WarnLine "Could not determine the service account; leaving the host upgrade state directory ACL unchanged."
        return
    }

    Invoke-Icacls -ArgumentList @(
        $StateDirectory,
        "/grant:r",
        "${servicePrincipal}:(OI)(CI)M"
    )
    Write-InfoLine "Granted the selected service account modify access to $StateDirectory."
}

function Grant-ClientProfileAccess {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$InstallerConfig
    )

    $readPaths = @($InstallerConfig.ProfileSettings.ReadPaths)
    foreach ($readPath in $readPaths) {
        if ([string]::IsNullOrWhiteSpace($readPath)) {
            continue
        }

        Grant-ReadAccessToPath -Path $readPath -ServiceAccountConfig $InstallerConfig.ServiceAccount
    }
}

function Stop-SatelliteService {
    param(
        [switch]$AlreadyConfirmed
    )

    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        return
    }

    if ($service.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
        return
    }

    if ((-not $AlreadyConfirmed.IsPresent) -and (-not (Read-Confirmation -Prompt "Stop the existing $script:ServiceName service now?"))) {
        Stop-WithMessage "Aborted before stopping the service."
    }

    Write-InfoLine "Stopping $script:ServiceName ..."
    Stop-Service -Name $script:ServiceName -ErrorAction Stop
    $service.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(45))
}

function Invoke-Sc {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList,

        [string]$FailureMessage = "sc.exe failed while configuring the Windows service."
    )

    & sc.exe @ArgumentList | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Stop-WithMessage $FailureMessage
    }
}

function Invoke-ScWithOptionalPassword {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList,

        [pscustomobject]$ServiceAccountConfig,

        [string]$FailureMessage = "sc.exe failed while configuring the Windows service."
    )

    if ($null -eq $ServiceAccountConfig -or -not $ServiceAccountConfig.RequiresPassword) {
        Invoke-Sc -ArgumentList $ArgumentList -FailureMessage $FailureMessage
        return
    }

    $plainPassword = ConvertTo-PlainText -SecureValue $ServiceAccountConfig.Password
    try {
        $argumentsWithPassword = @($ArgumentList)
        $argumentsWithPassword += @("password=", $plainPassword)
        Invoke-Sc -ArgumentList $argumentsWithPassword -FailureMessage $FailureMessage
    }
    finally {
        $plainPassword = $null
    }
}

function Set-ServiceEnvironment {
    $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\" + $script:ServiceName
    $existingValues = @()
    try {
        $property = Get-ItemProperty -LiteralPath $registryPath -Name "Environment" -ErrorAction Stop
        if ($null -ne $property.Environment) {
            $existingValues = @($property.Environment)
        }
    }
    catch {
        $existingValues = @()
    }

    $newValues = @()
    foreach ($entry in $existingValues) {
        if (-not ([string]$entry).StartsWith("DOTNET_ENVIRONMENT=", [StringComparison]::OrdinalIgnoreCase)) {
            $newValues += $entry
        }
    }

    $newValues += "DOTNET_ENVIRONMENT=Production"
    New-ItemProperty -LiteralPath $registryPath -Name "Environment" -PropertyType MultiString -Value ([string[]]$newValues) -Force | Out-Null
}

function Set-ServiceRegistration {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath,

        [pscustomobject]$ServiceAccountConfig
    )

    $binaryPath = '"' + $ExecutablePath + '"'
    $serviceRecord = Get-ServiceRecord

    if ($null -eq $serviceRecord) {
        if ($null -eq $ServiceAccountConfig) {
            Stop-WithMessage "Service account configuration is required when creating $script:ServiceName."
        }

        Write-InfoLine "Creating Windows service $script:ServiceName ..."
        $serviceArguments = @(
            "create",
            $script:ServiceName,
            "binPath=",
            $binaryPath,
            "start=",
            "delayed-auto",
            "obj=",
            $ServiceAccountConfig.ScObjectName,
            "DisplayName=",
            $script:ServiceDisplayName
        )
        Invoke-ScWithOptionalPassword -ArgumentList $serviceArguments -ServiceAccountConfig $ServiceAccountConfig -FailureMessage "sc.exe failed while creating the Windows service."
    }
    else {
        Write-InfoLine "Reconfiguring existing Windows service $script:ServiceName ..."
        $serviceArguments = @(
            "config",
            $script:ServiceName,
            "binPath=",
            $binaryPath,
            "start=",
            "delayed-auto",
            "DisplayName=",
            $script:ServiceDisplayName
        )
        if ($null -ne $ServiceAccountConfig) {
            $serviceArguments += @("obj=", $ServiceAccountConfig.ScObjectName)
        }

        Invoke-ScWithOptionalPassword -ArgumentList $serviceArguments -ServiceAccountConfig $ServiceAccountConfig -FailureMessage "sc.exe failed while reconfiguring the Windows service."
    }

    Invoke-Sc -ArgumentList @("description", $script:ServiceName, $script:ServiceDescription)
    Invoke-Sc -ArgumentList @("sidtype", $script:ServiceName, "unrestricted")
    Invoke-Sc -ArgumentList @(
        "failure",
        $script:ServiceName,
        "reset=",
        "86400",
        "actions=",
        "restart/60000/restart/300000/restart/900000"
    )
    Invoke-Sc -ArgumentList @("failureflag", $script:ServiceName, "1")
    Set-ServiceImagePath -ExecutablePath $ExecutablePath
    Set-ServiceEnvironment
}

function Set-ServiceImagePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath
    )

    # Windows PowerShell 5.1 native-argument quoting can strip the embedded
    # quotes around a binPath value on its way into sc.exe, silently
    # registering an UNQUOTED image path.  For a path containing spaces that
    # is both a hijack risk (the classic unquoted-service-path issue) and the
    # cause of wrong install-directory resolution on upgrade.  Writing the
    # registry value directly is deterministic, so enforce the quoted form
    # here regardless of what sc.exe recorded.
    $registryPath = "HKLM:\SYSTEM\CurrentControlSet\Services\" + $script:ServiceName
    $quotedImagePath = '"' + $ExecutablePath + '"'
    $currentImagePath = (Get-ItemProperty -LiteralPath $registryPath -Name "ImagePath" -ErrorAction SilentlyContinue).ImagePath
    if ($currentImagePath -cne $quotedImagePath) {
        Set-ItemProperty -LiteralPath $registryPath -Name "ImagePath" -Value $quotedImagePath
        Write-InfoLine "Enforced quoted service image path: $quotedImagePath"
    }
}

function Get-RelevantApplicationEvents {
    param(
        [datetime]$Since = (Get-Date).AddDays(-1),

        [int]$MaxEvents = 5
    )

    $selectedEvents = @()
    try {
        $recentEvents = Get-WinEvent -FilterHashtable @{ LogName = "Application"; StartTime = $Since } -MaxEvents 100 -ErrorAction Stop
    }
    catch {
        return $selectedEvents
    }

    foreach ($eventEntry in $recentEvents) {
        $providerName = [string]$eventEntry.ProviderName
        $message = [string]$eventEntry.Message
        $isRelevant = $false

        if ($providerName.IndexOf("Viegard", [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $isRelevant = $true
        }

        if ($message.IndexOf("Viegard pipeline host", [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $isRelevant = $true
        }

        if ($message.IndexOf("ViegardSatellite", [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $isRelevant = $true
        }

        if ($message.IndexOf("Viegard.PipelineHost", [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $isRelevant = $true
        }

        if ($isRelevant) {
            $selectedEvents += $eventEntry
            if ($selectedEvents.Count -ge $MaxEvents) {
                return $selectedEvents
            }
        }
    }

    return $selectedEvents
}

function Write-EventEntries {
    param(
        [object[]]$Events
    )

    if ($null -eq $Events -or $Events.Count -eq 0) {
        Write-WarnLine "No recent matching Application event-log entries were found."
        return
    }

    Write-InfoLine "Recent relevant Application event-log entries:"
    foreach ($eventEntry in $Events) {
        $message = ([string]$eventEntry.Message) -replace "[\r\n]+", " "
        if ($message.Length -gt 260) {
            $message = $message.Substring(0, 260) + "..."
        }

        $line = ("  {0:u} {1}: {2}" -f $eventEntry.TimeCreated, $eventEntry.ProviderName, $message)
        [Console]::Out.WriteLine($line)
    }
}

function Test-StartupErrorEvent {
    param(
        [Parameter(Mandatory = $true)]
        [object]$EventEntry
    )

    $providerName = [string]$EventEntry.ProviderName
    if (-not $providerName.Equals("Viegard.PipelineHost", [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    if ($null -eq $EventEntry.Level) {
        return $false
    }

    $levelValue = [int]$EventEntry.Level
    return ($levelValue -gt 0 -and $levelValue -le 2)
}

function Write-StartupEventEntries {
    param(
        [object[]]$Events
    )

    if ($null -eq $Events -or $Events.Count -eq 0) {
        Write-InfoLine "No new relevant Viegard Application event-log entries were found in the startup window."
        return
    }

    Write-InfoLine "Relevant Application event-log entries from the startup window:"
    foreach ($eventEntry in $Events) {
        $message = ([string]$eventEntry.Message) -replace "[\r\n]+", " "
        if ($message.Length -gt 260) {
            $message = $message.Substring(0, 260) + "..."
        }

        $levelLabel = [string]$eventEntry.LevelDisplayName
        if ([string]::IsNullOrWhiteSpace($levelLabel)) {
            $levelLabel = "Level " + ([string]$eventEntry.Level)
        }

        $line = ("  {0:u} {1} {2}: {3}" -f $eventEntry.TimeCreated, $levelLabel, $eventEntry.ProviderName, $message)
        [Console]::Out.WriteLine($line)
    }
}

function Test-SatelliteStartup {
    param(
        [datetime]$Since
    )

    $events = @()
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
        if ($null -eq $service) {
            Stop-WithMessage "Service $script:ServiceName was not found after registration."
        }

        if ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
            Stop-WithMessage "Service $script:ServiceName is $($service.Status), not Running."
        }

        $events = Get-RelevantApplicationEvents -Since $Since -MaxEvents 8
        $startupErrors = @()
        foreach ($eventEntry in $events) {
            if (Test-StartupErrorEvent -EventEntry $eventEntry) {
                $startupErrors += $eventEntry
            }
        }

        if ($startupErrors.Count -gt 0) {
            Write-StartupEventEntries -Events $events
            Stop-WithMessage "Service $script:ServiceName reached Running, but new Viegard.PipelineHost Error-level Application event(s) appeared during startup."
        }

        if ($attempt -lt 6) {
            Start-Sleep -Seconds 5
        }
    }

    Write-StartupEventEntries -Events $events
    Write-InfoLine "Service $script:ServiceName is Running; no startup errors in the Application log."
}

function Start-SatelliteService {
    $startedAt = Get-Date
    Write-InfoLine "Starting $script:ServiceName ..."
    Start-Service -Name $script:ServiceName -ErrorAction Stop
    $service = Get-Service -Name $script:ServiceName -ErrorAction Stop
    $service.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(45))
    Test-SatelliteStartup -Since $startedAt
}

function Read-ConfigFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot
    )

    $configurationPath = Join-Path (Join-Path $InstallRoot "app") "appsettings.Production.json"
    if (-not (Test-Path -LiteralPath $configurationPath -PathType Leaf)) {
        return $null
    }

    try {
        $rawJson = [System.IO.File]::ReadAllText($configurationPath)
        return ($rawJson | ConvertFrom-Json)
    }
    catch {
        Write-WarnLine "Could not read appsettings.Production.json."
        return $null
    }
}

function Get-ConfiguredHostUpgradeStateDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot
    )

    $configuration = Read-ConfigFile -InstallRoot $InstallRoot
    if ($null -ne $configuration -and $null -ne $configuration.PSObject.Properties["Viegard"] -and $null -ne $configuration.Viegard) {
        $viegardSection = $configuration.Viegard
        if ($null -eq $viegardSection.PSObject.Properties["HostUpgradeAgent"]) {
            return Get-HostUpgradeStateDirectory -Target (Get-DefaultHostUpgradeTarget)
        }

        $agentSection = $viegardSection.HostUpgradeAgent
        if ($null -ne $agentSection -and $null -ne $agentSection.PSObject.Properties["StateDirectory"] -and (-not [string]::IsNullOrWhiteSpace([string]$agentSection.StateDirectory))) {
            return [string]$agentSection.StateDirectory
        }

        if ($null -ne $agentSection -and $null -ne $agentSection.PSObject.Properties["Target"] -and (-not [string]::IsNullOrWhiteSpace([string]$agentSection.Target))) {
            return Get-HostUpgradeStateDirectory -Target ([string]$agentSection.Target)
        }
    }

    return Get-HostUpgradeStateDirectory -Target (Get-DefaultHostUpgradeTarget)
}

function Get-InstallConfiguration {
    $effectiveInstallDir = Get-EffectiveInstallDir
    $appDirectory = Join-Path $effectiveInstallDir "app"
    $secretsDirectory = Join-Path $effectiveInstallDir "secrets"
    $passwordFile = Join-Path $secretsDirectory $script:DatabasePasswordSecretName

    $profileSettings = & $script:ClientProfile.CollectSettings
    $serviceAccountConfig = Get-ServiceAccountConfiguration

    if (Test-ParameterProvided -Name "PostgresHost") {
        if ([string]::IsNullOrWhiteSpace($PostgresHost)) {
            Stop-WithMessage "PostgresHost is required."
        }

        $databaseHostName = $PostgresHost
    }
    else {
        $databaseHostName = Read-TextValue -Prompt "PostgreSQL host"
    }

    if (Test-ParameterProvided -Name "PostgresPort") {
        $databasePort = $PostgresPort
    }
    else {
        $databasePort = Read-PortValue -DefaultValue 5432
    }

    if (Test-ParameterProvided -Name "PostgresDatabase") {
        if ([string]::IsNullOrWhiteSpace($PostgresDatabase)) {
            Stop-WithMessage "PostgresDatabase is required."
        }

        $databaseName = $PostgresDatabase
    }
    else {
        $databaseName = Read-TextValue -Prompt "PostgreSQL database" -DefaultValue "viegard"
    }

    $databaseSchema = Get-SchemaValue

    if (Test-ParameterProvided -Name "PostgresUsername") {
        if ([string]::IsNullOrWhiteSpace($PostgresUsername)) {
            Stop-WithMessage "PostgresUsername is required."
        }

        $databaseUsername = $PostgresUsername
    }
    else {
        $databaseUsername = Read-TextValue -Prompt "PostgreSQL username"
    }

    # TLS is required for satellite connections (D-0062).  VerifyFull needs a
    # server certificate whose name matches PostgresHost and that chains to a
    # root trusted by this host or supplied through PostgresRootCertificate.
    $databaseRootCertificate = $null
    if (Test-ParameterProvided -Name "PostgresRootCertificate") {
        if ([string]::IsNullOrWhiteSpace($PostgresRootCertificate) -or -not (Test-Path -LiteralPath $PostgresRootCertificate -PathType Leaf)) {
            Stop-WithMessage "PostgresRootCertificate must be the path of an existing PEM root certificate file."
        }

        if ($PostgresSslMode -eq "Require") {
            Stop-WithMessage "PostgresRootCertificate requires PostgresSslMode VerifyCA or VerifyFull."
        }

        $databaseRootCertificate = (Resolve-Path -LiteralPath $PostgresRootCertificate).ProviderPath
    }

    $databasePassword = $null
    if (Test-Path -LiteralPath $passwordFile -PathType Leaf) {
        Write-InfoLine "Existing database password secret will be kept: $passwordFile"
    }
    elseif (Test-ParameterProvided -Name "PostgresPassword") {
        if ($null -eq $PostgresPassword -or -not (Test-SecureStringHasValue -SecureValue $PostgresPassword)) {
            Stop-WithMessage "PostgresPassword is required when the local secret file does not exist."
        }

        $databasePassword = $PostgresPassword
    }
    else {
        $databasePassword = Read-SecureValue
    }

    if (Test-ParameterProvided -Name "InstanceId") {
        if ([string]::IsNullOrWhiteSpace($InstanceId)) {
            Stop-WithMessage "InstanceId is required and must differ between MDaemon hosts."
        }

        $hostInstanceId = $InstanceId
    }
    else {
        $suggestedInstanceId = $script:ClientProfile.InstanceIdPrefix + "-" + $env:COMPUTERNAME
        while ($true) {
            $candidate = Read-TextValue -Prompt ("Instance ID, required and unique per MDaemon host.  Suggested value: " + $suggestedInstanceId) -Required $true
            if (-not [string]::IsNullOrWhiteSpace($candidate)) {
                $hostInstanceId = $candidate
                break
            }
        }
    }

    $upgradeTarget = Get-HostUpgradeTargetValue
    $stateDirectory = Get-HostUpgradeStateDirectory -Target $upgradeTarget
    $repositoryRoot = Get-RepositoryRoot
    $satelliteScriptPath = Get-SatelliteScriptPath -RepositoryRoot $repositoryRoot
    $autoUpgradeTaskName = Get-AutoUpgradeTaskName

    Write-InfoLine "Testing TCP connectivity to ${databaseHostName}:$databasePort ..."
    if (-not (Test-TcpConnect -ServerName $databaseHostName -PortNumber $databasePort)) {
        Write-WarnLine "Could not connect to PostgreSQL at ${databaseHostName}:$databasePort from this host."
        if (-not (Read-Confirmation -Prompt "Continue anyway?  The service will not ingest until this TCP path works.")) {
            Stop-WithMessage "Aborted because PostgreSQL is unreachable."
        }
    }

    return [pscustomobject]@{
        Client = $script:ClientProfile.Name
        ServiceName = $script:ServiceName
        ServiceDisplayName = $script:ServiceDisplayName
        ServiceDescription = $script:ServiceDescription
        InstallDir = $effectiveInstallDir
        AppDirectory = $appDirectory
        SecretsDirectory = $secretsDirectory
        PasswordFile = $passwordFile
        ProfileSettings = $profileSettings
        ServiceAccount = $serviceAccountConfig
        PostgresHost = $databaseHostName
        PostgresPort = $databasePort
        PostgresDatabase = $databaseName
        PostgresUsername = $databaseUsername
        PostgresSchema = $databaseSchema
        PostgresSslMode = $PostgresSslMode
        PostgresRootCertificate = $databaseRootCertificate
        PostgresPassword = $databasePassword
        InstanceId = $hostInstanceId
        HostUpgradeTarget = $upgradeTarget
        StateDirectory = $stateDirectory
        SatelliteScriptPath = $satelliteScriptPath
        CloneRoot = $repositoryRoot
        AutoUpgradeTaskName = $autoUpgradeTaskName
    }
}

function Write-InstallSummary {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$InstallerConfig
    )

    Write-InfoLine "Install summary:"
    [Console]::Out.WriteLine("  Service name: $script:ServiceName")
    [Console]::Out.WriteLine("  Client:       " + $InstallerConfig.Client)
    [Console]::Out.WriteLine("  Account:      " + $InstallerConfig.ServiceAccount.AccountName + " (" + $InstallerConfig.ServiceAccount.Choice + ")")
    [Console]::Out.WriteLine("  Install dir:  " + $InstallerConfig.InstallDir)
    [Console]::Out.WriteLine("  Instance ID:  " + $InstallerConfig.InstanceId)
    [Console]::Out.WriteLine("  Upgrade target: " + $InstallerConfig.HostUpgradeTarget)
    [Console]::Out.WriteLine("  Upgrade state: " + $InstallerConfig.StateDirectory)
    $summaryLines = & $script:ClientProfile.GetSummaryLines $InstallerConfig.ProfileSettings
    foreach ($summaryLine in $summaryLines) {
        [Console]::Out.WriteLine($summaryLine)
    }
    [Console]::Out.WriteLine("  Postgres:     " + $InstallerConfig.PostgresHost + ":" + $InstallerConfig.PostgresPort + "/" + $InstallerConfig.PostgresDatabase + " schema " + $InstallerConfig.PostgresSchema)
    [Console]::Out.WriteLine("")
    Write-InfoLine "Next steps:"
    [Console]::Out.WriteLine("  Confirm the Viegard VM firewall allows this host to reach PostgreSQL TCP 5432.")
    [Console]::Out.WriteLine("  Open the admin UI /queues page and look for telemetry from instance " + $InstallerConfig.InstanceId + ".")
}

function Invoke-Install {
    if (-not (Test-Administrator)) {
        Stop-WithMessage "The install command must run from an elevated PowerShell session."
    }

    if (-not (Test-CommandAvailable -Name "git")) {
        Stop-WithMessage "git is required.  Install Git for Windows and re-run this script."
    }

    if (-not (Test-Dotnet10Sdk)) {
        Stop-WithMessage ".NET 10 SDK is required.  Install it from https://dotnet.microsoft.com/download/dotnet/10.0 and re-run this script.  The installer does not download prerequisites."
    }

    $repositoryRoot = Initialize-ManagedRepository
    if ((Test-SignedUpdatesRequired) -or -not [string]::IsNullOrWhiteSpace($Pin)) {
        Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("fetch", "origin", "--tags") | Out-Null
        Move-ToVerifiedTarget -RepositoryRoot $repositoryRoot | Out-Null
    }
    else {
        Write-WarnLine "UNVERIFIED INSTALL: signature verification was not requested.  Use -RequireSigned (see docs\satellite-windows.md, Signed updates)."
    }

    $installerConfig = Get-InstallConfiguration
    $serviceRecord = Get-ServiceRecord
    if ($null -ne $serviceRecord) {
        Stop-SatelliteService
    }

    Invoke-PipelinePublish -RepositoryRoot $repositoryRoot -AppDirectory $installerConfig.AppDirectory
    $configurationWritten = Write-SatelliteConfiguration -InstallerConfig $installerConfig
    if (-not $configurationWritten) {
        Merge-SatelliteConfiguration -AppDirectory $installerConfig.AppDirectory -RepositoryRoot $repositoryRoot | Out-Null
    }

    Set-InitialSecretsAcl -SecretsDirectory $installerConfig.SecretsDirectory
    if ($null -ne $installerConfig.PostgresPassword) {
        Write-SecretFile -Path $installerConfig.PasswordFile -Secret $installerConfig.PostgresPassword
    }
    elseif (-not (Test-Path -LiteralPath $installerConfig.PasswordFile -PathType Leaf)) {
        Stop-WithMessage "The database password secret file is missing: $($installerConfig.PasswordFile)"
    }

    $executablePath = Join-Path $installerConfig.AppDirectory "Viegard.PipelineHost.exe"
    Set-ServiceRegistration -ExecutablePath $executablePath -ServiceAccountConfig $installerConfig.ServiceAccount
    Set-SecretsAcl -SecretsDirectory $installerConfig.SecretsDirectory -PasswordFile $installerConfig.PasswordFile -ServiceAccountConfig $installerConfig.ServiceAccount
    Set-HostUpgradeStateDirectoryAcl -StateDirectory $installerConfig.StateDirectory -ServiceAccountConfig $installerConfig.ServiceAccount
    Grant-ClientProfileAccess -InstallerConfig $installerConfig
    Start-SatelliteService
    if (-not $configurationWritten) {
        Write-WarnLine "The summary reflects prompted values, but the existing appsettings.Production.json was kept."
    }
    Write-InstallSummary -InstallerConfig $installerConfig
}

function Invoke-Upgrade {
    if (-not (Test-Administrator)) {
        Stop-WithMessage "The upgrade command must run from an elevated PowerShell session."
    }

    if (-not (Test-CommandAvailable -Name "git")) {
        Stop-WithMessage "git is required for upgrade."
    }

    if (-not (Test-Dotnet10Sdk)) {
        Stop-WithMessage ".NET 10 SDK is required.  Install it from https://dotnet.microsoft.com/download/dotnet/10.0 and re-run this script.  The installer does not download prerequisites."
    }

    $repositoryRoot = Initialize-ManagedRepository
    $dirtyLines = @(Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("status", "--porcelain"))
    if ($dirtyLines.Count -gt 0) {
        Stop-WithMessage "The repository has local changes.  Review them before running upgrade."
    }

    $beforeCommit = (@(Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]
    Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("fetch", "origin", "--tags") | Out-Null

    $targetCommit = Move-ToVerifiedTarget -RepositoryRoot $repositoryRoot
    $afterCommit = (@(Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]

    $effectiveInstallDir = Get-EffectiveInstallDir
    $appDirectory = Join-Path $effectiveInstallDir "app"
    $deployedCommit = Get-DeployedCommitMarker -AppDirectory $appDirectory
    $deployedMatchesClone = (-not [string]::IsNullOrWhiteSpace($deployedCommit)) -and $deployedCommit.Equals($afterCommit, [StringComparison]::OrdinalIgnoreCase)
    $configurationMerged = Merge-SatelliteConfiguration -AppDirectory $appDirectory -RepositoryRoot $repositoryRoot
    Update-AutoUpgradeTaskAction -RepositoryRoot $repositoryRoot
    $stateDirectory = Get-ConfiguredHostUpgradeStateDirectory -InstallRoot $effectiveInstallDir

    if ($deployedMatchesClone -and (-not $Force.IsPresent)) {
        Set-HostUpgradeStateDirectoryAcl -StateDirectory $stateDirectory
        if ($configurationMerged) {
            Write-InfoLine "Configuration defaults were added; restarting the satellite service to apply them."
            Stop-SatelliteService -AlreadyConfirmed
            Start-SatelliteService
            Write-InfoLine "Upgrade complete."
            return
        }

        Write-InfoLine ("Already up to date; clone at " + (Get-ShortCommit -Commit $afterCommit) + ", deployed binary at " + (Get-DeployedCommitLabel -Commit $deployedCommit) + "; nothing to do.  Use -Force to republish anyway.")
        return
    }

    if ($beforeCommit -ne $afterCommit) {
        Write-InfoLine ("Updated " + $beforeCommit.Substring(0, 7) + ".." + $afterCommit.Substring(0, 7) + ".")
    }

    if ($Force.IsPresent) {
        Write-InfoLine ("Force requested; clone at " + (Get-ShortCommit -Commit $afterCommit) + ", deployed binary at " + (Get-DeployedCommitLabel -Commit $deployedCommit) + "; republishing.")
    }
    elseif ([string]::IsNullOrWhiteSpace($deployedCommit)) {
        Write-InfoLine ("Clone at " + (Get-ShortCommit -Commit $afterCommit) + ", deployed binary unknown - predates commit tracking; republishing.")
    }
    else {
        Write-InfoLine ("Clone at " + (Get-ShortCommit -Commit $afterCommit) + ", deployed binary at " + (Get-ShortCommit -Commit $deployedCommit) + "; republishing.")
    }

    if (-not (Read-Confirmation -Prompt "Stop, republish, and restart the $script:ServiceName service now?")) {
        Stop-WithMessage "Aborted before upgrade restart."
    }

    if (-not (Test-Path -LiteralPath (Join-Path $appDirectory "Viegard.PipelineHost.exe") -PathType Leaf)) {
        Stop-WithMessage ("The resolved install directory does not contain an existing satellite deployment: " + $appDirectory + ".  The service image path may be misregistered.  Re-run install with -InstallDir pointing at the original install directory (for example 'C:\Program Files\Viegard Satellite\" + $script:ClientProfile.Name + "').")
    }

    $serviceAccountConfig = $null
    if ((Test-ParameterProvided -Name "ServiceAccount") -or (Test-ParameterProvided -Name "CustomServiceAccountName") -or (Test-ParameterProvided -Name "CustomServiceAccountPassword")) {
        $serviceAccountConfig = Get-ServiceAccountConfiguration
    }

    Stop-SatelliteService -AlreadyConfirmed
    Invoke-PipelinePublish -RepositoryRoot $repositoryRoot -AppDirectory $appDirectory -PreserveConfiguration $true
    Merge-SatelliteConfiguration -AppDirectory $appDirectory -RepositoryRoot $repositoryRoot | Out-Null

    $executablePath = Join-Path $appDirectory "Viegard.PipelineHost.exe"
    Set-ServiceRegistration -ExecutablePath $executablePath -ServiceAccountConfig $serviceAccountConfig
    Set-HostUpgradeStateDirectoryAcl -StateDirectory $stateDirectory -ServiceAccountConfig $serviceAccountConfig
    if ($null -ne $serviceAccountConfig) {
        $secretsDirectory = Join-Path $effectiveInstallDir "secrets"
        $passwordFile = Join-Path $secretsDirectory $script:DatabasePasswordSecretName
        if (Test-Path -LiteralPath $passwordFile -PathType Leaf) {
            Set-SecretsAcl -SecretsDirectory $secretsDirectory -PasswordFile $passwordFile -ServiceAccountConfig $serviceAccountConfig
        }
        else {
            Write-WarnLine "Database password secret not found; skipping secret ACL refresh."
        }

        $configuration = Read-ConfigFile -InstallRoot $effectiveInstallDir
        if ($null -ne $configuration) {
            $profileSettings = & $script:ClientProfile.ReadSettingsFromConfiguration $configuration
            $profileConfig = [pscustomobject]@{
                ProfileSettings = $profileSettings
                ServiceAccount = $serviceAccountConfig
            }
            Grant-ClientProfileAccess -InstallerConfig $profileConfig
        }
        else {
            Write-WarnLine "Could not refresh client source ACLs because the preserved configuration was not readable."
        }
    }

    Start-SatelliteService
    Write-InfoLine "Upgrade complete."
}

function Write-Status {
    $effectiveInstallDir = Get-EffectiveInstallDir
    $appDirectory = Join-Path $effectiveInstallDir "app"
    $repositoryRoot = Get-RepositoryRoot
    $cloneCommit = (@(Get-GitOutput -RepositoryRoot $repositoryRoot -ArgumentList @("rev-parse", "HEAD")))[0]
    $deployedCommit = Get-DeployedCommitMarker -AppDirectory $appDirectory
    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $serviceRecord = Get-ServiceRecord

    if ($null -eq $service) {
        Write-WarnLine "Service $script:ServiceName is not installed."
    }
    else {
        Write-InfoLine ("Service state: " + $service.Status)
        if ($null -ne $serviceRecord -and $serviceRecord.ProcessId -gt 0) {
            try {
                $processIdValue = [int]$serviceRecord.ProcessId
                $process = Get-Process -Id $processIdValue -ErrorAction Stop
                $uptime = (Get-Date) - $process.StartTime
                Write-InfoLine ("Uptime: " + ("{0:dd\.hh\:mm\:ss}" -f $uptime))
            }
            catch {
                Write-WarnLine "Could not determine service uptime."
            }
        }
    }

    Write-InfoLine "Install dir: $effectiveInstallDir"
    Write-InfoLine ("Clone commit: " + (Get-ShortCommit -Commit $cloneCommit))
    Write-InfoLine ("Deployed commit: " + (Get-DeployedCommitLabel -Commit $deployedCommit))
    if ((-not [string]::IsNullOrWhiteSpace($deployedCommit)) -and (-not $deployedCommit.Equals($cloneCommit, [StringComparison]::OrdinalIgnoreCase))) {
        Write-WarnLine "Clone HEAD and deployed binary differ; run upgrade to republish the service."
    }

    $configuration = Read-ConfigFile -InstallRoot $effectiveInstallDir
    if ($null -eq $configuration) {
        Write-WarnLine "No readable appsettings.Production.json found under the install app directory."
    }
    else {
        $configuredInstanceId = [string]$configuration.Viegard.Host.InstanceId
        $databaseHostName = [string]$configuration.Viegard.Database.Host
        $databasePort = [int]$configuration.Viegard.Database.Port
        $databaseName = [string]$configuration.Viegard.Database.Name
        $databaseSchema = [string]$configuration.Viegard.Database.Schema
        $upgradeTarget = $null
        $agentSection = $null
        if ($null -ne $configuration.Viegard.PSObject.Properties["HostUpgradeAgent"]) {
            $agentSection = $configuration.Viegard.HostUpgradeAgent
        }

        if ($null -ne $agentSection -and $null -ne $agentSection.PSObject.Properties["Target"]) {
            $upgradeTarget = [string]$agentSection.Target
        }

        Write-InfoLine "Instance ID: $configuredInstanceId"
        if (-not [string]::IsNullOrWhiteSpace($upgradeTarget)) {
            Write-InfoLine "Admin UI upgrade target: $upgradeTarget"
        }

        $stateDirectory = Get-ConfiguredHostUpgradeStateDirectory -InstallRoot $effectiveInstallDir
        Write-InfoLine "Upgrade state directory: $stateDirectory"
        Write-InfoLine "Postgres target: ${databaseHostName}:$databasePort/$databaseName schema $databaseSchema"
        if (Test-TcpConnect -ServerName $databaseHostName -PortNumber $databasePort) {
            Write-InfoLine "Postgres TCP check: reachable."
        }
        else {
            Write-WarnLine "Postgres TCP check: unreachable."
        }
    }

    $events = Get-RelevantApplicationEvents -Since (Get-Date).AddDays(-3) -MaxEvents 8
    Write-EventEntries -Events $events
}

function Get-AutoUpgradeTaskName {
    return $script:AutoUpgradeTaskNamePrefix + $script:ClientProfile.Name + $script:AutoUpgradeTaskNameSuffix
}

function Get-AutoUpgradeStartTime {
    $parsedTime = [datetime]::MinValue
    $formatProvider = [System.Globalization.CultureInfo]::InvariantCulture
    $styles = [System.Globalization.DateTimeStyles]::None
    if (-not [datetime]::TryParseExact($Time, "HH:mm", $formatProvider, $styles, [ref]$parsedTime)) {
        Stop-WithMessage "Time must use HH:mm 24-hour local format, for example 03:30."
    }

    return $parsedTime
}

function ConvertTo-ProcessArgument {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    return '"' + $Value.Replace('"', '\"') + '"'
}

function Get-AutoUpgradeTaskArgumentList {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    $scriptPath = Get-SatelliteScriptPath -RepositoryRoot $RepositoryRoot
    $taskArguments = @(
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        (ConvertTo-ProcessArgument -Value $scriptPath),
        "upgrade",
        "-Client",
        (ConvertTo-ProcessArgument -Value $script:ClientProfile.Name),
        "-Yes"
    )
    if ($RequireSigned.IsPresent) {
        $taskArguments += "-RequireSigned"
        if (-not [string]::IsNullOrWhiteSpace($AllowedSignersFile)) {
            $taskArguments += @("-AllowedSignersFile", (ConvertTo-ProcessArgument -Value $AllowedSignersFile))
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Pin)) {
        $taskArguments += @("-Pin", (ConvertTo-ProcessArgument -Value $Pin))
    }

    return $taskArguments -join " "
}

function Get-ServiceAccountIdentity {
    $service = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $script:ServiceName.Replace("'", "''") + "'") -ErrorAction SilentlyContinue
    $accountName = $null
    if ($null -ne $service -and -not [string]::IsNullOrWhiteSpace([string]$service.StartName)) {
        $accountName = [string]$service.StartName
    }
    else {
        $accountName = "NT SERVICE\" + $script:ServiceName
    }

    if ($accountName.StartsWith(".\", [StringComparison]::Ordinal)) {
        $accountName = $env:COMPUTERNAME + "\" + $accountName.Substring(2)
    }

    return $accountName
}

function Set-AutoUpgradeTaskPermissions {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TaskName
    )

    # Task Scheduler's default security descriptor lets only Administrators
    # and SYSTEM start a task.  The satellite service runs as a non-admin
    # account and triggers the auto-upgrade task on demand for UI-driven
    # upgrades, so grant that account read and execute on the task.
    $accountName = Get-ServiceAccountIdentity
    $accountSid = $null
    try {
        $account = New-Object System.Security.Principal.NTAccount($accountName)
        $accountSid = ($account.Translate([System.Security.Principal.SecurityIdentifier])).Value
    }
    catch {
        Write-WarnLine ("Could not resolve a SID for service account " + $accountName + ".  UI-driven upgrades will fail with access denied until the service account is granted permission to start scheduled task " + $TaskName + ".")
        return
    }

    try {
        $scheduler = New-Object -ComObject "Schedule.Service"
        $scheduler.Connect()
        $task = $scheduler.GetFolder("\").GetTask($TaskName)
        $sddl = [string]$task.GetSecurityDescriptor(7)
        if ($sddl -like ("*" + $accountSid + "*")) {
            return
        }

        $task.SetSecurityDescriptor(($sddl + "(A;;GRGX;;;" + $accountSid + ")"), 0)
        Write-InfoLine ("Granted " + $accountName + " permission to read and start scheduled task " + $TaskName + ".")
    }
    catch {
        Write-WarnLine ("Could not grant " + $accountName + " permission to start scheduled task " + $TaskName + ": " + $_.Exception.Message)
    }
}

function Update-AutoUpgradeTaskAction {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot
    )

    $taskName = Get-AutoUpgradeTaskName
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -eq $task) {
        return
    }

    Set-AutoUpgradeTaskPermissions -TaskName $taskName

    $expectedScriptPath = Get-SatelliteScriptPath -RepositoryRoot $RepositoryRoot
    $needsUpdate = $false
    foreach ($existingAction in @($task.Actions)) {
        $argumentText = [string]$existingAction.Arguments
        if ($argumentText -notlike ("*" + $expectedScriptPath + "*")) {
            $needsUpdate = $true
        }
    }

    if (-not $needsUpdate) {
        return
    }

    $argumentList = Get-AutoUpgradeTaskArgumentList -RepositoryRoot $RepositoryRoot
    $newAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argumentList -WorkingDirectory $RepositoryRoot
    Set-ScheduledTask -TaskName $taskName -Action $newAction | Out-Null
    Write-InfoLine ("Repointed scheduled task " + $taskName + " at the managed clone script " + $expectedScriptPath + ".")
}

function Register-AutoUpgradeTask {
    if (-not (Test-Administrator)) {
        Stop-WithMessage "The register-autoupgrade command must run from an elevated PowerShell session."
    }

    $repositoryRoot = Initialize-ManagedRepository
    $startTime = Get-AutoUpgradeStartTime
    $taskName = Get-AutoUpgradeTaskName
    $argumentList = Get-AutoUpgradeTaskArgumentList -RepositoryRoot $repositoryRoot

    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argumentList -WorkingDirectory $repositoryRoot
    if ($Daily.IsPresent) {
        $trigger = New-ScheduledTaskTrigger -Daily -At $startTime
        $scheduleText = "daily"
    }
    else {
        $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At $startTime
        $scheduleText = "weekly on Sunday"
    }

    Register-ScheduledTask `
        -TaskName $taskName `
        -Action $action `
        -Trigger $trigger `
        -User "SYSTEM" `
        -RunLevel Highest `
        -Description ("Runs Viegard satellite upgrade for " + $script:ClientProfile.Name + " as SYSTEM.") `
        -Force | Out-Null

    Set-AutoUpgradeTaskPermissions -TaskName $taskName
    Write-InfoLine ("Registered scheduled task " + $taskName + " to run " + $scheduleText + " at " + $Time + " local time.")
    Write-InfoLine ("Task action: powershell.exe " + $argumentList)
}

function Unregister-AutoUpgradeTask {
    if (-not (Test-Administrator)) {
        Stop-WithMessage "The unregister-autoupgrade command must run from an elevated PowerShell session."
    }

    $taskName = Get-AutoUpgradeTaskName
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -eq $task) {
        Write-WarnLine "Scheduled task $taskName is not registered."
        return
    }

    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Write-InfoLine "Unregistered scheduled task $taskName."
}

if ([string]::IsNullOrWhiteSpace($Command)) {
    Write-Usage
    exit 1
}

Initialize-ClientProfile

if ($Command -eq "install") {
    Invoke-Install
}
elseif ($Command -eq "upgrade") {
    Invoke-Upgrade
}
elseif ($Command -eq "status") {
    Write-Status
}
elseif ($Command -eq "register-autoupgrade") {
    Register-AutoUpgradeTask
}
elseif ($Command -eq "unregister-autoupgrade") {
    Unregister-AutoUpgradeTask
}
else {
    Write-Usage
    exit 1
}
