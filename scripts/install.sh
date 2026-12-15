#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "=== dev-mcp-server installer (macOS / Linux) ==="

if ! command -v dart >/dev/null 2>&1; then
  echo "Error: Dart SDK is required (>= 3.10.0)."
  echo "Install Dart:"
  echo "  macOS (Homebrew): brew tap dart-lang/dart && brew install dart"
  echo "  Linux / Official: https://dart.dev/get-dart"
  exit 1
fi

echo "Using $(dart --version)"

echo "Fetching dependencies for dev_mcp_core and dev_mcp_cli..."
dart pub get --directory="$ROOT_DIR/packages/dev_mcp_core"
dart pub get --directory="$ROOT_DIR/packages/dev_mcp_cli"

if [[ ! -f "$ROOT_DIR/apps/dev_mcp_web/build/web/index.html" ]]; then
  if command -v flutter >/dev/null 2>&1; then
    echo "Building Flutter Web UI..."
    (cd "$ROOT_DIR/apps/dev_mcp_web" && flutter pub get && flutter build web)
  else
    echo "Warning: apps/dev_mcp_web/build/web not found and Flutter is not installed."
    echo "CLI commands work immediately; install Flutter to build the web UI: https://docs.flutter.dev/get-started/install"
  fi
fi

echo "Activating 'dev-mcp' globally..."
dart pub global activate --source path "$ROOT_DIR/packages/dev_mcp_cli"

PUB_BIN="$HOME/.pub-cache/bin"
if [[ ":$PATH:" != *":$PUB_BIN:"* ]]; then
  echo ""
  echo "Note: Add Dart's global bin directory to your PATH to run 'dev-mcp' from anywhere:"
  echo "  export PATH=\"\$PATH:$PUB_BIN\""
fi

echo ""
echo "Running 'dev-mcp doctor'..."
dart run "$ROOT_DIR/packages/dev_mcp_cli/bin/dev_mcp.dart" doctor

echo ""
echo "Ready! Try:"
echo "  dev-mcp ui \"$ROOT_DIR/examples/notes-api-express\""
