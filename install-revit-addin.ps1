#Requires -Version 5.0
<#
  install-revit-addin.ps1
  Copyright (c) 2026 Arman Arisman. Licensed under the MIT License.

  Installs the "Export to SketchUp" Revit add-in.
  Uses pre-compiled binaries (.NET 4.8 for Revit 2021-2024, .NET 8.0 for Revit 2025+)
  for instant zero-dependency installation without requiring Visual Studio or .NET SDK.
#>

param(
    [string]$Version,
    [switch]$All,
    [switch]$NoWait
)

$ErrorActionPreference = "Stop"
$ScriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir  = Join-Path $ScriptDir "RevitAddin"
$PrebuiltDir = Join-Path $ProjectDir "Prebuilt"

function Write-Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host "    $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "    $msg" -ForegroundColor Yellow }
function Write-Fail($msg) { Write-Host "    $msg" -ForegroundColor Red }

try {
    Write-Host "======================================================"
    Write-Host "  Revit Add-in Installer -> SketchUp Bridge"
    Write-Host "  Copyright (c) 2026 Arman Arisman (MIT License)"
    Write-Host "======================================================"

    Write-Step "Detecting installed Revit versions..."

    $detectedVersions = @()

    # 1. Scan default Program Files location
    $autodeskDir = "C:\Program Files\Autodesk"
    if (Test-Path $autodeskDir) {
        $revitFolders = Get-ChildItem $autodeskDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "^Revit (\d{4})$" }
        foreach ($folder in $revitFolders) {
            if ($folder.Name -match "^Revit (\d{4})$") {
                $ver = $Matches[1]
                if ($detectedVersions -notcontains $ver) {
                    $detectedVersions += $ver
                }
            }
        }
    }

    # 2. Also check Revit Addins root for existing version folders as supplementary detection
    $addinsRoot = Join-Path $env:APPDATA "Autodesk\Revit\Addins"
    if (Test-Path $addinsRoot) {
        $userAddinFolders = Get-ChildItem $addinsRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "^\d{4}$" }
        foreach ($folder in $userAddinFolders) {
            $ver = $folder.Name
            if ($detectedVersions -notcontains $ver) {
                $detectedVersions += $ver
            }
        }
    }

    # Sort versions
    $detectedVersions = $detectedVersions | Sort-Object

    if (-not $detectedVersions -or $detectedVersions.Count -eq 0) {
        Write-Fail "No Revit installation or Addins directory found."
        Write-Fail "Please ensure Autodesk Revit is installed on this computer."
        throw "Revit not found."
    }

    $targetsToInstall = @()

    if ($All) {
        $targetsToInstall = $detectedVersions
        Write-Ok "Target: ALL detected versions ($($detectedVersions -join ', '))"
    } elseif ($Version) {
        $targetsToInstall = @($Version)
        Write-Ok "Target: Revit $Version"
    } elseif ($detectedVersions.Count -eq 1) {
        $singleVer = $detectedVersions[0]
        Write-Ok "Found Revit $singleVer"
        $targetsToInstall += $singleVer
    } else {
        Write-Host "    Multiple Revit versions found:"
        for ($i = 0; $i -lt $detectedVersions.Count; $i++) {
            Write-Host "      [$i] Revit $($detectedVersions[$i])"
        }
        Write-Host "      [A] Install to ALL detected versions (Recommended)" -ForegroundColor Yellow

        $choice = Read-Host "`n    Enter number or 'A'"
        $trimmed = if ($choice) { $choice.Trim().ToUpper() } else { "A" }

        if ($trimmed -eq "A" -or $trimmed -eq "ALL" -or $trimmed -eq "") {
            $targetsToInstall = $detectedVersions
            Write-Ok "Selected: ALL versions ($($detectedVersions -join ', '))"
        } else {
            $parsedIdx = 0
            if ([int]::TryParse($trimmed, [ref]$parsedIdx) -and $parsedIdx -ge 0 -and $parsedIdx -lt $detectedVersions.Count) {
                $targetsToInstall += $detectedVersions[$parsedIdx]
                Write-Ok "Selected: Revit $($detectedVersions[$parsedIdx])"
            } else {
                Write-Fail "'$choice' is not a valid choice."
                throw "Invalid version selection."
            }
        }
    }

    # Process installation for each selected Revit version
    foreach ($revitVersion in $targetsToInstall) {
        Write-Step "Installing add-in for Revit $revitVersion..."

        $targetFramework = if ([int]$revitVersion -ge 2025) { "net8.0" } else { "net48" }
        $prebuiltDll = Join-Path $PrebuiltDir "$targetFramework\RevitToSketchUpExporter.dll"
        $addinManifest = Join-Path $ProjectDir "RevitToSketchUpExporter.addin"

        $installedDll = $null

        # Check for pre-compiled binary
        if (Test-Path $prebuiltDll) {
            Write-Ok "Using pre-compiled binary ($targetFramework)"
            $installedDll = $prebuiltDll
        } else {
            # Fallback for developers who cloned repository without prebuilts
            Write-Warn "Pre-compiled binary not found at $prebuiltDll. Attempting compilation from source..."
            
            $csproj = Join-Path $ProjectDir "RevitToSketchUpExporter.csproj"
            if (-not (Test-Path $csproj)) {
                throw "Cannot find $csproj to build."
            }

            $dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
            if ($dotnet) {
                Write-Ok "Building with dotnet CLI..."
                & dotnet build $csproj -c Release -p:RevitVersion=$revitVersion 2>&1 | ForEach-Object { Write-Host "    $_" }
                if ($LASTEXITCODE -eq 0) {
                    $built = Get-ChildItem -Path $ProjectDir -Recurse -Filter "RevitToSketchUpExporter.dll" -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending | Select-Object -First 1
                    if ($built) { $installedDll = $built.FullName }
                }
            }

            if (-not $installedDll) {
                Write-Fail "Could not install binary for Revit $revitVersion."
                Write-Fail "Please ensure RevitAddin/Prebuilt folder is intact."
                throw "Binary not found for Revit $revitVersion."
            }
        }

        # Destination folder in %APPDATA%\Autodesk\Revit\Addins\<Year>
        $destinationFolder = Join-Path $env:APPDATA "Autodesk\Revit\Addins\$revitVersion"
        if (-not (Test-Path $destinationFolder)) {
            New-Item -ItemType Directory -Path $destinationFolder -Force | Out-Null
        }

        Copy-Item -Path $installedDll -Destination (Join-Path $destinationFolder "RevitToSketchUpExporter.dll") -Force
        Copy-Item -Path $addinManifest -Destination (Join-Path $destinationFolder "RevitToSketchUpExporter.addin") -Force

        Write-Ok "Successfully installed in: $destinationFolder"
    }

    Write-Host "`n======================================================" -ForegroundColor Green
    Write-Host "  INSTALLATION COMPLETED SUCCESSFULLY!" -ForegroundColor Green
    Write-Host "  1. Open or restart Autodesk Revit." -ForegroundColor Green
    Write-Host "  2. The 'SketchUp Bridge' panel is ready in the Add-Ins tab." -ForegroundColor Green
    Write-Host "======================================================" -ForegroundColor Green

} catch {
    Write-Host "`n======================================================" -ForegroundColor Red
    Write-Host "  INSTALLATION FAILED" -ForegroundColor Red
    Write-Host "======================================================" -ForegroundColor Red
    Write-Host "Error details: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    if (-not $NoWait -and -not [Console]::IsInputRedirected) {
        Write-Host ""
        Read-Host "Press Enter to close this window"
    }
}
