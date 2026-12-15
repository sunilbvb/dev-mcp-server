$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

Write-Host "=== dev-mcp-server installer (Windows) ===" -ForegroundColor Cyan

if (-not (Get-Command dart -ErrorAction SilentlyContinue)) {
    Write-Host "Error: Dart SDK is required (>= 3.10.0)." -ForegroundColor Red
    Write-Host "Install Dart on Windows:"
    Write-Host "  winget install Google.DartSDK"
    Write-Host "  or Chocolatey: choco install dart-sdk"
    Write-Host "  or Official: https://dart.dev/get-dart"
    exit 1
}

dart --version

Write-Host "Fetching dependencies for dev_mcp_core and dev_mcp_cli..."
dart pub get --directory="$RootDir\packages\dev_mcp_core"
dart pub get --directory="$RootDir\packages\dev_mcp_cli"

$WebIndex = Join-Path $RootDir "apps\dev_mcp_web\build\web\index.html"
if (-not (Test-Path $WebIndex)) {
    if (Get-Command flutter -ErrorAction SilentlyContinue) {
        Write-Host "Building Flutter Web UI..."
        Push-Location (Join-Path $RootDir "apps\dev_mcp_web")
        flutter pub get
        flutter build web
        Pop-Location
    } else {
        Write-Warning "apps\dev_mcp_web\build\web not found and Flutter is not installed."
    }
}

Write-Host "Activating 'dev-mcp' globally..."
dart pub global activate --source path "$RootDir\packages\dev_mcp_cli"

$PubBin = Join-Path $env:LOCALAPPDATA "Pub\Cache\bin"
if ($env:Path -notlike "*$PubBin*") {
    Write-Host ""
    Write-Host "Note: Add Dart's Pub Cache bin directory to your User PATH:" -ForegroundColor Yellow
    Write-Host "  $PubBin"
}

Write-Host ""
dart run "$RootDir\packages\dev_mcp_cli\bin\dev_mcp.dart" doctor

Write-Host ""
Write-Host "Ready! Try:" -ForegroundColor Green
Write-Host "  dev-mcp ui `"$RootDir\examples\notes-api-express`""
