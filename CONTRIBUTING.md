# Contributing to dev-mcp-server

Thank you for your interest in contributing to **dev-mcp-server**! We welcome issues, scanner additions, documentation improvements, and pull requests.

## Prerequisites

- **Dart SDK `>= 3.10.0`** (required for `dev_mcp_core` and `dev_mcp_cli`)
- **Flutter SDK** (required to build/run `apps/dev_mcp_web`; built automatically by `scripts/install.sh` / `scripts/install.ps1`)
- **Git** (optional, required for remote GitHub repository scanning)

Verify your setup on macOS, Linux, or Windows:

```bash
dart run packages/dev_mcp_cli/bin/dev_mcp.dart doctor
```

## Repository Structure

```text
dev-mcp-server/
├── packages/
│   ├── dev_mcp_core/   # Scanners, Capability Report models, SafetyClassifier, WorkflowGrouper, DriftDetector, Generator
│   └── dev_mcp_cli/    # `dev-mcp` CLI, `shelf` HTTP API server, `stdio` MCP bridge, Gemini/offline chat agent
├── apps/
│   └── dev_mcp_web/    # Flutter Web Studio UI
├── examples/           # Sample Express & FastAPI projects
├── scripts/            # Cross-platform setup scripts (install.sh, install.ps1)
└── docs/               # Architecture & scanner docs
```

## Development Workflow

1. **Fetch dependencies & run tests:**
   ```bash
   cd packages/dev_mcp_core && dart pub get && dart analyze && dart test
   cd ../dev_mcp_cli && dart pub get && dart analyze && dart test
   cd ../../apps/dev_mcp_web && flutter pub get && flutter analyze && flutter test
   ```

2. **Rebuild Flutter Web UI (after editing `apps/dev_mcp_web`):**
   ```bash
   cd apps/dev_mcp_web
   flutter build web
   ```

3. **Run live UI during Flutter Web development:**
   - Terminal 1: `dart run packages/dev_mcp_cli/bin/dev_mcp.dart ui examples/notes-api-express --no-open`
   - Terminal 2: `cd apps/dev_mcp_web && flutter run -d chrome`

## Adding a New Scanner or Structure Template

1. Keep `packages/dev_mcp_core/lib/models.dart` **100% platform-agnostic** (no `dart:io`) so `apps/dev_mcp_web` compiles cleanly for Web.
2. Update `StackDetector` (`lib/src/scanners/stack_detector.dart`) if your stack introduces new manifests, workspace packages, architecture hints, or `ConfigRequirement`s.
3. Implement `CapabilityScanner` (`lib/src/scanners/capability_scanner.dart`) under `packages/dev_mcp_core/lib/src/scanners/`.
4. Emit `CapabilityOperation` entries with accurate `sourceFile`, `sourceLine`, `ParameterSpec`s, and `fingerprint` (`computeOperationFingerprint`). Use `method: 'INSPECT'` with `metadata['inspectPayload']` for read-only workspace/route metadata tools, or `metadata['workingDirectory']` for monorepo CLI tools.
5. Register the scanner in `ProjectScanner` (`lib/src/scanners/project_scanner.dart`) and verify `SafetyClassifier` classifies its operations conservatively.
6. If adding a new architecture template, register its ID and non-destructive `preview`/`apply` entries in `StructureScaffolder` (`lib/src/scanners/structure_scaffolder.dart`) and `StackDetector`.
7. Add unit tests in `packages/dev_mcp_core/test/` (and rebuild `apps/dev_mcp_web` if UI code changed).

## Pull Request Checklist

- [ ] `dart analyze` reports 0 issues in `dev_mcp_core` and `dev_mcp_cli`.
- [ ] `flutter analyze` reports 0 issues in `dev_mcp_web`.
- [ ] All unit, integration, and widget tests pass.
- [ ] Any new scanner never reads or stores secret values from `.env` files.
- [ ] New features work on macOS, Linux, and Windows (use `path` package for paths and cross-platform process flags).
