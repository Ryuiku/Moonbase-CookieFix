# Build script for Moonfin Jellyfin plugin
# Creates a release ZIP with proper structure for plugin manifest
# Usage: .\build.ps1 [-Version "1.1.0.0"] [-TargetAbi "10.10.0"]

param(
    [string]$Version = "1.9.1.0",
    [string]$TargetAbi = "10.10.0"
)

$ErrorActionPreference = "Stop"

$BuildTimestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
$RootDir = $PSScriptRoot
$BackendDir = Join-Path $RootDir "backend"
$FrontendDir = Join-Path $RootDir "frontend"

Write-Host "Building Moonfin v${Version} for Jellyfin ${TargetAbi}..."
Write-Host "Build Time: ${BuildTimestamp}"

# Validate expected Flutter web bundle location
$FrontendIndex = Join-Path $FrontendDir "index.html"
if (-not (Test-Path $FrontendIndex)) {
    Write-Host ""
    Write-Host "Warning: frontend/index.html not found."
    Write-Host "Run Mobile-Desktop/build-web-plugin.sh before packaging if you need bundled web assets."
}

# Build the .NET plugin
Write-Host ""
Write-Host "--- Building server plugin ---"
$CsprojPath = Join-Path $BackendDir "Moonfin.Server.csproj"
dotnet build $CsprojPath -c Release
if ($LASTEXITCODE -ne 0) { throw "dotnet build failed" }

# Read manifest.json early. It's the source of truth for plugin identity
# (guid, name, description, etc.) and its per-version changelog, both of
# which meta.json below needs. Computing one shared timestamp here also
# keeps meta.json and manifest.json stamped identically for this build.
$ManifestFile = Join-Path $RootDir "manifest.json"
$Manifest = $null
if (Test-Path $ManifestFile) {
    # Read as UTF-8 explicitly, Get-Content defaults to the system codepage on
    # Windows PowerShell 5.1 and would mangle non-ASCII characters
    $Manifest = [System.IO.File]::ReadAllText($ManifestFile) | ConvertFrom-Json
    # ConvertFrom-Json silently unwraps a single-element JSON array into a bare
    # object rather than a one-item array. Force it back into a real array so
    # indexing and re-serialization below behave the same regardless of how
    # many plugin entries the manifest has.
    $Manifest = @($Manifest)
}
$Timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss")

# Create release directory
$ReleaseDir = Join-Path $RootDir "release"
if (Test-Path $ReleaseDir) { Remove-Item $ReleaseDir -Recurse -Force }
New-Item -ItemType Directory -Path $ReleaseDir | Out-Null

# Copy DLL to release folder
$DllName = "Moonfin.Server.dll"
$DllPath = Join-Path $BackendDir "bin\Release\net8.0\${DllName}"
Copy-Item $DllPath $ReleaseDir

# Write meta.json alongside the DLL. Jellyfin requires this file in every
# plugin directory to identify the plugin (guid/name/version) and to
# allowlist which DLLs it's permitted to load. build.ps1 previously didn't
# generate it at all, which is fine for updating an existing install (the
# old meta.json is just left in place) but breaks a clean manual install
# into an empty plugin folder. We source the plugin identity fields from
# manifest.json rather than hardcoding a second copy that could drift out
# of sync with it over time.
if ($Manifest) {
    $PluginEntry = $Manifest[0]
    $CurrentVersionEntry = $PluginEntry.versions[0]

    $Meta = [ordered]@{
        category    = $PluginEntry.category
        changelog   = $CurrentVersionEntry.changelog
        description = $PluginEntry.description
        guid        = $PluginEntry.guid
        name        = $PluginEntry.name
        overview    = $PluginEntry.overview
        owner       = $PluginEntry.owner
        targetAbi   = "${TargetAbi}.0"
        timestamp   = "${Timestamp}Z"
        version     = $Version
        status      = "Active"
        autoUpdate  = $true
        assemblies  = @($DllName)
    }

    $MetaJson = ConvertTo-Json -InputObject $Meta -Depth 10
    $MetaPath = Join-Path $ReleaseDir "meta.json"
    [System.IO.File]::WriteAllText($MetaPath, $MetaJson, (New-Object System.Text.UTF8Encoding $false))
    Write-Host "Generated meta.json from manifest.json"
} else {
    Write-Host ""
    Write-Host "Warning: manifest.json not found, skipping meta.json generation."
    Write-Host "The packaged plugin will be missing meta.json, which Jellyfin"
    Write-Host "requires for a clean manual install."
}

# Bundle Flutter web files next to plugin DLL for local/sideload installs
if (Test-Path $FrontendIndex) {
    $ReleaseFrontend = Join-Path $ReleaseDir "frontend"
    New-Item -ItemType Directory -Path $ReleaseFrontend -Force | Out-Null
    Copy-Item (Join-Path $FrontendDir "*") $ReleaseFrontend -Recurse -Force

    $NodeModules = Join-Path $ReleaseFrontend "node_modules"
    if (Test-Path $NodeModules) { Remove-Item $NodeModules -Recurse -Force }

    $PackageJson = Join-Path $ReleaseFrontend "package.json"
    if (Test-Path $PackageJson) { Remove-Item $PackageJson -Force }

    $PackageLock = Join-Path $ReleaseFrontend "package-lock.json"
    if (Test-Path $PackageLock) { Remove-Item $PackageLock -Force }
}

# Create the ZIP file
$ZipName = "Moonfin.Server-${Version}.zip"
$ZipPath = Join-Path $RootDir $ZipName
if (Test-Path $ZipPath) { Remove-Item $ZipPath -Force }
Compress-Archive -Path (Join-Path $ReleaseDir "*") -DestinationPath $ZipPath

# Calculate MD5 checksum
$Hash = (Get-FileHash $ZipPath -Algorithm MD5).Hash.ToUpper()

# Update manifest.json
if ($Manifest) {
    $Manifest[0].versions[0].version = $Version
    $Manifest[0].versions[0].targetAbi = "${TargetAbi}.0"
    $Manifest[0].versions[0].checksum = $Hash
    $Manifest[0].versions[0].timestamp = $Timestamp

    # -AsArray (ConvertTo-Json) requires PowerShell 6+; on Windows PowerShell 5.1
    # it doesn't exist, so guarantee array-shaped output manually instead. This
    # keeps a single-plugin manifest serializing as `[...]` rather than `{...}`.
    $Json = ConvertTo-Json -InputObject $Manifest -Depth 10
    if ($Manifest.Count -eq 1 -and -not $Json.TrimStart().StartsWith('[')) {
        $Json = "[$Json]"
    }
    [System.IO.File]::WriteAllText($ManifestFile, $Json, (New-Object System.Text.UTF8Encoding $false))
    Write-Host "Updated manifest.json with new checksum and version"
}

# Cleanup
Remove-Item $ReleaseDir -Recurse -Force

Write-Host ""
Write-Host "========================================="
Write-Host "Build complete!"
Write-Host "Build Time: ${BuildTimestamp}"
Write-Host "========================================="
Write-Host "ZIP file: $ZipName"
Write-Host "MD5 Checksum: $Hash"
Write-Host "Manifest updated: manifest.json"
Write-Host "========================================="
Write-Host ""
Write-Host "Done!"
