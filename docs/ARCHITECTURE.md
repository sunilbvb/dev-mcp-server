# Architecture

`dev-mcp-server` is organized as a cross-platform Dart & Flutter Web workspace designed around a **Capability Report first** workflow with stack-aware readiness diagnostics, universal fallback scanning, safe scaffolding, Meta-MCP agent orchestration, and automated MCP security auditing.

## System Flow

```text
  Local Folder / Git URL / OpenAPI Spec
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
        │     • UniversalFallbackScanner                │
        │       (Fastify/Hono/Koa, Ruby, PHP, .NET,     │
        │        Elixir, GraphQL, gRPC, just/Task/sh,   │
        │        Python argparse, Compose + baseline    │
        │        INSPECT fallback)                      │
        │     • CliScanner / DbSchemaScanner            │
        │     • EnvScanner (keys only — never values)   │
        └───────────────────────┬───────────────────────┘
                                │
        (Optional) AiDiscoveryService (--ai-discover / --auto-ai)
                   + RulesFileManager (--save-rules)
                                │
                                ▼
                 SafetyClassifier + WorkflowGrouper
                                │
                                ▼
                      CapabilityReport (JSON)
          ├── Review, Scaffold (StructureScaffolder), & Toggle in Web UI
          ├── Orchestrate autonomously via Meta-MCP (`dev-mcp mcp`)
          ├── Audit any MCP server via `McpServerAuditor` (`dev-mcp audit`)
          └── Generate via `McpServerGenerator`:
                ├── bin/server.dart       (MCP JSON-RPC 2024-11-05: stdio & --http,
                │                          preflight, annotations, resources, prompts,
                │                          HTTP / CLI / QUERY / INSPECT engines)
                ├── test/smoke_test.dart  (tests enabled tools + confirm guards)
                ├── AGENTS.md             (AI coding agent guide)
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
  - `StackDetector`: Detects stacks (including Dart/Flutter/Melos, Node/Express/Next/Nest/Fastify/Hono/Koa, Python/FastAPI/Flask/Django, Go, Rust, JVM, Ruby/Rails, PHP/Laravel, C#/.NET/ASP.NET, Elixir/Phoenix, GraphQL, gRPC/Protobuf, plus extension-based fallback languages), multi-package topologies, architecture hints, missing/satisfied prerequisites, and ranked `StructureSuggestion`s.
  - `CapabilityScanner` implementations: `DartFlutterMelosScanner`, `MultiStackRouteScanner`, `RulesScanner`, `UniversalFallbackScanner` (alternative frameworks, contracts, task runners, Docker Compose, plus baseline `INSPECT` synthesis for undocumented repos), plus `OpenApiScanner`, `ExpressScanner`, `FastApiScanner`, `CliScanner`, `DbSchemaScanner`, `EnvScanner`.
  - `RulesFileManager`: Safely reads and upserts explicit operations into `<project>/.dev-mcp/rules.yaml` while preserving existing `operations:` and `rules:` entries.
  - `StructureScaffolder`: Previews (`create` vs `skip`) and non-destructively applies stack templates (`flutter-melos-monorepo`, `flutter-feature-first`, `flutter-layer-first`, `node-express-modular`, `python-fastapi-modular`, `openapi-starter`, `non-invasive-rules`), then re-scans via `ProjectScanner`.
  - `SafetyClassifier`, `WorkflowGrouper`, `DriftDetector`, `McpServerAuditor` (scores MCP servers `0–100` for prompt injection, unguarded execution/destructive tools, missing/mismatched annotations, secret-like args, weak descriptions, and context token bloat), and `McpServerGenerator` (emits server with annotations, 4 MCP resources, 2 MCP prompts, `smoke_test.dart`, `AGENTS.md`, `configs/`, `metaMcpConfigs`, `Dockerfile`, and `README.md`).

### 2. `packages/dev_mcp_cli`
- **`bin/dev_mcp.dart`**: Cross-platform CLI (`scan`, `init`, `generate`, `check`, `regenerate`, `ui`, `mcp`, `audit`, `doctor`, `build`).
- **`lib/src/ui_server.dart`**: `shelf` HTTP API server + static Flutter Web host + live MCP bridge. Full request/response payloads and headers are documented in [API.md](API.md#1-local-studio-backend-api-dev-mcp-ui):
  - `GET /api/health`, `GET /api/state`
  - `POST /api/scan`, `PUT /api/report`
  - `POST /api/structure/preview`, `POST /api/structure/apply`
  - `POST /api/discover-ai`, `POST /api/polish`
  - `POST /api/generate`, `POST /api/check`, `POST /api/smoke-test`, `POST /api/audit`
  - `POST /api/mcp/start`, `POST /api/mcp/stop`, `GET /api/mcp/tools`, `POST /api/mcp/call`, `POST /api/chat`
- **`lib/src/meta_mcp_server.dart`**: `MetaMcpServer` (`dev-mcp mcp`) exposing `scan_project`, `scaffold_structure`, `register_custom_rule`, `generate_mcp_server`, `check_mcp_drift`, `run_mcp_smoke_test`, and `audit_mcp_server` over `stdio` JSON-RPC 2.0.
- **`lib/src/mcp_auditor_runner.dart`**: `McpAuditRunner` connecting to external HTTP `/mcp` endpoints or `stdio` commands to collect `initialize`, `tools/list`, `resources/list`, and `prompts/list` and evaluate them with `McpServerAuditor`.
- **`lib/src/mcp_bridge.dart`**: Spawns the generated `bin/server.dart` over `stdio` and serializes JSON-RPC `initialize`, `tools/list`, and `tools/call`.
- **`lib/src/chat_agent.dart` & `lib/src/ai_discovery.dart`**: Multi-turn chat agent (offline deterministic matcher + BYO Gemini API) and secret-safe `--ai-discover` / `--auto-ai` capability discovery service.
- **`lib/src/runtime_utils.dart`**: Cross-platform Dart executable resolution, browser launch, and shallow `git clone` helpers.

### 3. `apps/dev_mcp_web`
- Flutter Web application sharing models directly from `dev_mcp_core`.
- Provides the 4-tab studio plus **Import OpenAPI**, **AI Discover**, and **Polish with AI** actions:
  1. **Capability Report**: Metrics, `.env` audit banner, **Tech Stack, Workspace & Required Configurations** banner, **Suggested MCP-Ready Structures** cards with dry-run preview/apply dialog, search/safety filters, safe presets, inline editing, risk reasons, and confirmation guards.
  2. **Workflow Groups**: Toggle between per-endpoint tools and grouped task tools (`manage_notes`, `melos_workspace`, `flutter_toolchain`, `custom_rules`, etc.).
  3. **Generate & Configs**: Base URL / auth env var mapping, server generation, smoke-test runner, drift checker, **Audit MCP** runner, one-click copyable IDE/CI configs, **`AGENTS.md`**, and **Meta-MCP** (`dev-mcp mcp`) configs.
  4. **Inspector & Chat**: Schema-driven dynamic input forms generated from each tool's `inputSchema`, raw JSON-RPC traces, and multi-turn test chat.

## Safety Model

1. **Read-Only First:** `GET`, `HEAD`, `OPTIONS`, `QUERY`, `INSPECT`, and read-only CLI scripts (`test`, `lint`, `status`, `check`, `analyze`, `format`, `info`, `version`, `help`, `list`, `inspect`, `typecheck`, `fmt`) are enabled by default.
2. **Write & Destructive Opt-In:** `POST`/`PUT`/`PATCH`, mutating CLI scripts, and destructive operations (`DELETE`, `/admin/*`, `/internal/*`, `/system/*`, `/debug/*`, `/sudo/*`, `purge`/`reset`/`drop`/`wipe`/`revoke` patterns) start **disabled**—including any tools proposed via `--ai-discover` / `--auto-ai`.
3. **Confirmation Guard:** Operations marked `requiresConfirmation: true` refuse to execute unless `{"confirm": true}` is passed explicitly.
4. **MCP Annotations:** Every generated tool emits `readOnlyHint`, `destructiveHint`, `idempotentHint`, and `openWorldHint` so clients can auto-approve reads and prompt on destructive actions.
5. **Secret Isolation:** `EnvScanner` extracts only key names from `.env*` files; `AiDiscoveryService` and `UniversalFallbackScanner` skip `.env*`, `.pem`, `.key`, `.p12`, `.pfx`, `.jks`, `.keystore`, `.tfvars`, `id_rsa*`, `*secret*`, and `*credential*` files; generated servers read secrets at runtime from `Platform.environment[authEnvVar]`.
6. **Non-Destructive Scaffolding & Read-Only SQLite Guards:** `StructureScaffolder` skips existing files unless explicitly overwritten, and generated `QUERY` tools validate filter columns against schema metadata and run `sqlite3` with `-readonly`.
7. **Automated Auditing:** `McpServerAuditor` catches prompt-injection wording, unguarded shell/destructive tools, mismatched `destructiveHint`, secret-like arguments, weak descriptions, and context token bloat before servers reach production.

## Further Reading

- [API Reference (REST, MCP JSON-RPC, Meta-MCP & Gemini)](API.md)
- [Frequently Asked Questions (FAQ)](FAQ.md)
- [Getting Started Guide](GETTING_STARTED.md)
