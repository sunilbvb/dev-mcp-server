# dev_mcp_web

Flutter Web Studio UI for **dev-mcp-server**, sharing platform-agnostic models directly from `packages/dev_mcp_core` (`package:dev_mcp_core/models.dart`) and communicating with the local `dev-mcp ui` `shelf` server (`lib/services/api_client.dart`).

## Features

- **1. Capability Report (`lib/widgets/capability_report_tab.dart`)**:
  - Summary metric cards, secret-safe `.env` audit banner, and **Tech Stack, Workspace & Required Configurations** diagnostics.
  - **Suggested MCP-Ready Structures & Non-Invasive Adapters** with a dry-run preview (`CREATE` vs `SKIP`) and apply workflow.
  - Filter toolbar, safe presets, inline tool name/description/toggle editing, risk reasons, and confirmation guards.
- **2. Workflow Groups (`lib/widgets/workflow_groups_tab.dart`)**:
  - Toggle between raw per-endpoint tools and grouped workflow tools (`manage_notes`, `melos_workspace`, `flutter_toolchain`, `custom_rules`, etc.).
- **3. Generate & Configs (`lib/widgets/generate_export_tab.dart`)**:
  - Configure `BASE_URL`, `outputDir`, `authHeaderName`, `authEnvVar`, generate `.dev-mcp/`, run `smoke_test.dart`, check API drift, and run **Audit MCP** (`POST /api/audit`).
  - Copy ready-to-paste Claude Desktop, Cursor, VS Code, GitHub Actions CI, **`AGENTS.md`**, and **Meta-MCP** (`dev-mcp mcp`) configs.
- **4. Inspector & Chat (`lib/widgets/inspector_chat_tab.dart`)**:
  - Start/stop the live `stdio` MCP bridge, run schema-driven tool forms, inspect raw JSON-RPC requests/responses, and test multi-turn tool chat (offline or with BYO Gemini API key).
- **Header Actions (`lib/main.dart`)**:
  - **AI Discover** (`POST /api/discover-ai`), **Polish with AI** (`POST /api/polish`), and **Import OpenAPI** (`POST /api/scan`).

## Development & Build

```bash
# Run tests and analyzer
cd apps/dev_mcp_web
flutter analyze && flutter test

# Live hot-reload development against local backend
# Terminal 1 (repo root):
dart run packages/dev_mcp_cli/bin/dev_mcp.dart ui examples/notes-api-express --no-open
# Terminal 2 (apps/dev_mcp_web):
flutter run -d chrome

# Rebuild static web bundle served by `dev-mcp ui`
flutter build web
```

## Documentation

- [API Reference (all backend & MCP payloads/headers)](../../docs/API.md)
- [Frequently Asked Questions (FAQ)](../../docs/FAQ.md)
- [Architecture & Safety Model](../../docs/ARCHITECTURE.md)
