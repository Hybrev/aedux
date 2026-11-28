#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SignedDriverDirectory,

    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Fa-f0-9]{40}$')]
    [string] $SigningCertificateThumbprint,

    [Parameter(Mandatory)]
    [ValidatePattern('^https?://')]
    [string] $TimestampUrl,

    [string] $RuntimeDirectory,
    [string] $SignToolPath = 'signtool.exe',
    [string] $MakeNsisPath = "${env:ProgramFiles(x86)}\NSIS\makensis.exe",
    [string] $OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-Checked {
    param([string] $File, [string[]] $Arguments)

    & $File @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$File failed with exit code $LASTEXITCODE."
    }
}

function Assert-X64Image {
    param([string] $Path)

    $stream = [IO.File]::OpenRead($Path)
    $reader = [IO.BinaryReader]::new($stream)
    try {
        if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5a4d) {
            throw "Expected a Windows executable at $Path."
        }
        $stream.Position = 0x3c
        $header = $reader.ReadUInt32()
        if ($header -gt ($stream.Length - 6)) {
            throw "Invalid Windows executable header in $Path."
        }
        $stream.Position = $header
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw "Expected an x64 Windows executable at $Path."
        }
    } finally {
        $reader.Dispose()
    }
}

function Get-DriverVersion {
    param([string] $Inf)

    $match = [regex]::Match($Inf, '(?im)^\s*DriverVer\s*=\s*[^,\r\n]+,\s*(\d+(?:\.\d+){3})\s*$')
    if (-not $match.Success) {
        throw 'The driver INF must declare a four-part DriverVer.'
    }
    return $match.Groups[1].Value
}

function Sign-ReleaseFile {
    param([string] $Path)

    Invoke-Checked $signTool @(
        'sign', '/s', 'My', '/sha1', $SigningCertificateThumbprint,
        '/fd', 'SHA256', '/tr', $TimestampUrl, '/td', 'SHA256', $Path
    )
    Invoke-Checked $signTool @('verify', '/pa', '/tw', $Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Thumbprint -ne $SigningCertificateThumbprint) {
        throw "Signature publisher verification failed for $Path."
    }
}

if ($env:OS -ne 'Windows_NT' -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Package the Windows installer on an x64 Windows machine.'
}

$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$iconFile = 'app_icon.ico'
$iconSuffix = ''
switch ($env:AEDUX_LAUNCHER_ICON) {
    'outlined' {
        $iconFile = 'app_icon_outlined.ico'
        $iconSuffix = '-outlined'
    }
    'transparent' {
        $iconFile = 'app_icon_transparent.ico'
        $iconSuffix = '-transparent'
    }
    { -not $_ -or $_ -eq 'default' } {}
    default { throw 'Set AEDUX_LAUNCHER_ICON to default, outlined, or transparent.' }
}
$installerIcon = Join-Path $repo "windows\runner\resources\$iconFile"
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $repo 'build\windows\installer'
}
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$signTool = (Get-Command $SignToolPath -CommandType Application).Source
$makeNsis = (Get-Command $MakeNsisPath -CommandType Application).Source
$flutter = (Get-Command 'flutter.bat' -CommandType Application).Source
$driverSource = (Resolve-Path -LiteralPath $SignedDriverDirectory).Path

if (-not $RuntimeDirectory) {
    if (-not $env:VCToolsRedistDir) {
        throw 'Run from a Visual Studio Developer PowerShell or set -RuntimeDirectory to the x64 Microsoft.VC*.CRT directory.'
    }
    $crtDirectories = @(Get-ChildItem -LiteralPath (Join-Path $env:VCToolsRedistDir 'x64') -Directory -Filter 'Microsoft.VC*.CRT')
    if ($crtDirectories.Count -ne 1) {
        throw 'Set -RuntimeDirectory to the x64 Microsoft.VC*.CRT directory for the toolset used to build Aedux.'
    }
    $RuntimeDirectory = $crtDirectories[0].FullName
}
$crtFiles = @(Get-ChildItem -LiteralPath $RuntimeDirectory -File -Filter '*.dll')
$crtNames = @($crtFiles | ForEach-Object Name)
foreach ($required in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
    if ($required -notin $crtNames) {
        throw "The x64 Visual C++ runtime directory is missing $required."
    }
}

$certificate = Get-Item -LiteralPath "Cert:\CurrentUser\My\$SigningCertificateThumbprint"
if (-not $certificate.HasPrivateKey) {
    throw 'The release signing certificate has no accessible private key.'
}
$sha256 = [Security.Cryptography.SHA256]::Create()
try {
    $signerFingerprint = [BitConverter]::ToString($sha256.ComputeHash($certificate.RawData)).Replace('-', '')
} finally {
    $sha256.Dispose()
}

$temporary = Join-Path ([IO.Path]::GetTempPath()) "aedux-release-$([Guid]::NewGuid())"
$previousDriverDirectory = $env:AEVRO_SIGNED_DRIVER_DIR
$previousSigner = $env:AEDUX_EXTEND_SIGNER_SHA256
Push-Location -LiteralPath $repo
try {
    $driver = Join-Path $temporary 'driver'
    $payload = Join-Path $temporary 'app'
    New-Item -ItemType Directory -Path $temporary, $driver, $payload | Out-Null
    foreach ($file in @('IddSampleDriver.inf', 'IddSampleDriver.cat', 'IddSampleDriver.dll')) {
        Copy-Item -LiteralPath (Join-Path $driverSource $file) -Destination $driver
    }
    $inf = Join-Path $driver 'IddSampleDriver.inf'
    $catalog = Join-Path $driver 'IddSampleDriver.cat'
    $driverDll = Join-Path $driver 'IddSampleDriver.dll'
    $signedInf = Get-Content -LiteralPath $inf -Raw
    $sourceInf = Get-Content -LiteralPath 'windows\virtual_display_driver\IddSampleDriver.inf' -Raw
    if ((Get-DriverVersion $signedInf) -ne (Get-DriverVersion $sourceInf)) {
        throw 'The signed driver version does not match the driver in this checkout.'
    }
    if ($signedInf -notmatch '(?im)^\[Standard\.NTamd64\.10\.0\.\.\.22000\]\s*$' -or
        $signedInf -notmatch '(?im)^\s*%DeviceName%\s*=\s*MyDevice_Install\s*,\s*Root\\AeduxVirtualDisplay\s*$' -or
        $signedInf -notmatch '(?im)^\s*CatalogFile\s*=\s*IddSampleDriver\.cat\s*$') {
        throw 'Expected the stamped Windows 11 x64 INF for the Aedux virtual display.'
    }
    Assert-X64Image $driverDll
    foreach ($file in @($inf, $driverDll)) {
        Invoke-Checked $signTool @('verify', '/kp', '/o', '2:10.0.22000', '/c', $catalog, $file)
    }

    $env:AEVRO_SIGNED_DRIVER_DIR = $driver
    $env:AEDUX_EXTEND_SIGNER_SHA256 = $signerFingerprint
    Invoke-Checked $flutter @('build', 'windows', '--release')

    $bundle = Join-Path $repo 'build\windows\x64\runner\Release'
    $executables = @('aedux.exe', 'aedux-usb-relay.exe', 'install_aedux_display.exe')
    foreach ($file in $executables) {
        $source = Join-Path $bundle $file
        Assert-X64Image $source
        Copy-Item -LiteralPath $source -Destination $payload
    }
    foreach ($file in @('flutter_windows.dll', 'libwebrtc.dll', 'data\app.so', 'data\icudtl.dat', 'data\flutter_assets')) {
        if (-not (Test-Path -LiteralPath (Join-Path $bundle $file))) {
            throw "The Flutter release bundle is missing $file."
        }
    }
    Get-ChildItem -LiteralPath $bundle -File -Filter '*.dll' | Copy-Item -Destination $payload
    Copy-Item -LiteralPath (Join-Path $bundle 'data') -Destination $payload -Recurse
    foreach ($file in $crtFiles) {
        Assert-X64Image $file.FullName
        Copy-Item -LiteralPath $file.FullName -Destination $payload
    }
    Copy-Item -LiteralPath 'windows\virtual_display_driver\LICENSE' -Destination (Join-Path $payload 'Aedux-display-driver-LICENSE.txt')
    foreach ($file in $executables) {
        Sign-ReleaseFile (Join-Path $payload $file)
    }

    $appVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $payload 'aedux.exe'))
    $displayVersion = $appVersion.ProductVersion
    $fileVersion = @(
        $appVersion.FileMajorPart, $appVersion.FileMinorPart,
        $appVersion.FileBuildPart, $appVersion.FilePrivatePart
    ) -join '.'
    if ($displayVersion -notmatch '^\d+\.\d+\.\d+(?:\+\d+)?$' -or
        $fileVersion -notmatch '^\d+\.\d+\.\d+\.\d+$') {
        throw 'The Windows executable must contain a release product and file version.'
    }
    $installerName = "Aedux-$displayVersion$iconSuffix-windows-x64.exe"
    $installer = Join-Path $temporary $installerName
    Invoke-Checked $makeNsis @(
        '/WX', "/DAEDUX_PAYLOAD=$payload", "/DAEDUX_PACKAGE=$installer",
        "/DAEDUX_DISPLAY_VERSION=$displayVersion", "/DAEDUX_FILE_VERSION=$fileVersion",
        "/DAEDUX_INSTALLER_ICON=$installerIcon",
        (Join-Path $PSScriptRoot 'Aedux.nsi')
    )
    Sign-ReleaseFile $installer
    New-Item -ItemType Directory -Path $outputPath -Force | Out-Null
    $destination = Join-Path $outputPath $installerName
    $pendingInstaller = Join-Path $outputPath ".$installerName.$([Guid]::NewGuid()).tmp"
    try {
        Copy-Item -LiteralPath $installer -Destination $pendingInstaller
        if ([IO.File]::Exists($destination)) {
            [IO.File]::Replace($pendingInstaller, $destination, [System.Management.Automation.Language.NullString]::Value)
        } else {
            [IO.File]::Move($pendingInstaller, $destination)
        }
    } finally {
        if ([IO.File]::Exists($pendingInstaller)) {
            Remove-Item -LiteralPath $pendingInstaller -Force
        }
    }
    Write-Output "Windows installer built and verified at $destination"
} finally {
    $env:AEVRO_SIGNED_DRIVER_DIR = $previousDriverDirectory
    $env:AEDUX_EXTEND_SIGNER_SHA256 = $previousSigner
    Pop-Location
    if (Test-Path -LiteralPath $temporary) {
        Remove-Item -LiteralPath $temporary -Recurse -Force
    }
}
