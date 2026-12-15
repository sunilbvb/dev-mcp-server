# Architecture

`dev-mcp-server` is organized as a cross-platform Dart & Flutter Web workspace designed around a **Capability Report first** workflow with stack-aware readiness diagnostics and safe scaffolding.

## System Flow

```text
  Local Folder / GitHub URL / OpenAPI Spec
                    │
                    ▼
        ┌───────────────────────────────────────────────┐
        │                 dev_mcp_core                  │
        │  1. StackDetector -> ProjectProfile           │
        │     (stacks, workspace packages, hints,       │
        │      configRequirements, structureSuggestions)│
        │  2. Built-in & Pluggable CapabilityScanners   │
        │     • OpenApiScanner / ExpressScanner         │
        │     • FastApiScanner / MultiStackRouteScanner │
        │     • DartFlutterMelosScanner                 │
        │     • RulesScanner (.dev-mcp/rules.yaml)      │
        │     • CliScanner / DbSchemaScanner            │
        │     • EnvScanner (keys only — never values)   │
        └───────────────────────┬───────────────────────┘
                                │
             (Optional) AiDiscoveryService (--ai-discover)
                                │
                                ▼
                 SafetyClassifier + WorkflowGrouper
                                │
                                ▼
                      CapabilityReport (JSON)
          ├── Review, Scaffold (StructureScaffolder), & Toggle in Web UI
          └── Generate via `McpServerGenerator`:
                ├── bin/server.dart       (MCP JSON-RPC: stdio & --http,
                │                          preflight, HTTP/CLI/QUERY/INSPECT)
                ├── test/smoke_test.dart  (tests enabled tools + confirm guards)
                ├── capability-report.lock.json (drift baseline)
                ├── configs/              (Claude Desktop, Cursor, VS Code)
                └── Dockerfile
```

## Package Responsibilities

### 1. `packages/dev_mcp_core`
- **`lib/models.dart`**: Platform-agnostic models containing **no `dart:io`** so they compile cleanly in both Dart VM and Flutter Web:
  - `CapabilityReport`, `CapabilityOperation`, `ParameterSpec`, `OperationSafety`, `OperationSource` (`openApi`, `express`, `fastApi`, `cli`, `dbSchema`, `workspace`, `frameworkRoute`, `rules`, `aiDiscovery`, `manual`), `ToolGroup`, `EnvRequirement`, `DriftReport`
  - `ProjectProfile`, `WorkspacePackage`, `ConfigRequirement`, `StructureSuggestion`, `PlannedStructureFile`
- **`lib/dev_mcp_core.dart`**: VM/IO engine containing:
  - `StackDetector`: Detects stacks, multi-package topologies, architecture hints, missing/satisfied prerequisites, and ranked `StructureSuggestion`s.
  - `CapabilityScanner` implementations: `DartFlutterMelosScanner`, `MultiStackRouteScanner` (Next.js, NestJS, Go, Rust, Spring Boot, Flask, Django), `RulesScanner`, plus `OpenApiScanner`, `ExpressScanner`, `FastApiScanner`, `CliScanner`, `DbSchemaScanner`, `EnvScanner`.
  - `StructureScaffolder`: Previews (`create` vs `skip`) and non-destructively applies stack templates (`flutter-melos-monorepo`, `flutter-feature-first`, `flutter-layer-first`, `node-express-modular`, `python-fastapi-modular`, `openapi-starter`, `non-invasive-rules`), then re-scans via `ProjectScanner`.
  - `SafetyClassifier`, `WorkflowGrouper`, `DriftDetector`, and `McpServerGenerator`.

### 2. `packages/dev_mcp_cli`
- **`bin/dev_mcp.dart`**: Cross-platform CLI (`scan`, `init`, `generate`, `check`, `regenerate`, `ui`, `doctor`, `build`).
- **`lib/src/ui_server.dart`**: `shelf` HTTP API server + static Flutter Web host + live MCP bridge with endpoints:
  - `GET /api/health`, `GET /api/state`
  - `POST /api/scan`, `PUT /api/report`
  - `POST /api/structure/preview`, `POST /api/structure/apply`
  - `POST /api/discover-ai`, `POST /api/polish`
  - `POST /api/generate`, `POST /api/check`, `POST /api/smoke-test`
  - `POST /api/mcp/start`, `POST /api/mcp/stop`, `GET /api/mcp/tools`, `POST /api/mcp/call`, `POST /api/chat`
- **`lib/src/mcp_bridge.dart`**: Spawns the generated `bin/server.dart` over `stdio` and serializes JSON-RPC `initialize`, `tools/list`, and `tools/call`.
- **`lib/src/chat_agent.dart` & `lib/src/ai_discovery.dart`**: Multi-turn chat agent (offline deterministic matcher + BYO Gemini API) and secret-safe `--ai-discover` capability discovery service.

### 3. `apps/dev_mcp_web`
- Flutter Web application sharing models directly from `dev_mcp_core`.
- Provides the 4-tab studio plus **Import OpenAPI**, **AI Discover**, and **Polish with AI** actions:
  1. **Capability Report**: Metrics, `.env` audit banner, **Tech Stack, Workspace & Required Configurations** banner, **Suggested MCP-Ready Structures** cards with dry-run preview/apply dialog, search/safety filters, safe presets, inline editing, risk reasons, and confirmation guards.
  2. **Workflow Groups**: Toggle between per-endpoint tools and grouped task tools (`manage_notes`, `melos_workspace`, etc.).
  3. **Generate & Configs**: Base URL / auth env var mapping, server generation, smoke-test runner, drift checker, and one-click copyable IDE/CI configs.
  4. **Inspector & Chat**: Schema-driven dynamic input forms generated from each tool's `inputSchema`, raw JSON-RPC traces, and multi-turn test chat.

## Safety Model

1. **Read-Only First:** `GET`, `HEAD`, `OPTIONS`, `QUERY`, `INSPECT`, and read-only CLI scripts (`test`, `lint`, `status`, `check`, `analyze`, `format`, etc.) are enabled by default.
2. **Write & Destructive Opt-In:** `POST`/`PUT`/`PATCH`, mutating CLI scripts, and destructive operations (`DELETE`, `/admin/*`, `purge`/`reset`/`drop` patterns) start **disabled**—including any tools proposed via `--ai-discover`.
3. **Confirmation Guard:** Operations marked `requiresConfirmation: true` refuse to execute unless `{"confirm": true}` is passed explicitly.
4. **Secret Isolation:** `EnvScanner` extracts only key names from `.env*` files; `AiDiscoveryService` skips `.env*`, `.pem`, `.key`, `.p12`, `*secret*`, and `*credential*` files; generated servers read secrets at runtime from `Platform.environment[authEnvVar]`.
5. **Non-Destructive Scaffolding & Read-Only SQLite Guards:** `StructureScaffolder` skips existing files unless explicitly overwritten, and generated `QUERY` tools validate filter columns against schema metadata and run `sqlite3` with `-readonly`.
