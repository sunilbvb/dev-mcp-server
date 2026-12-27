# Getting Started with dev-mcp-server

This guide walks you through installing `dev-mcp-server`, scanning any codebase (REST APIs, Flutter/Melos monorepos, GraphQL/gRPC contracts, CLI tools, DB schemas, or completely unstandardized repos), scaffolding MCP-ready structures safely, testing and auditing servers, connecting the generated MCP server to Claude Desktop, Cursor, or VS Code, and running `dev-mcp mcp` as a Meta-MCP server for AI coding agents.

---

## 1. Prerequisites

| Tool | Required? | Purpose |
| :--- | :--- | :--- |
| **Dart SDK `>= 3.10.0`** | Required | Runs `dev-mcp` CLI, scanners, and generated MCP servers |
| **Flutter SDK** | Optional (for Web UI) | Builds `apps/dev_mcp_web` (only needed if rebuilding the UI) |
| **Git** | Optional | Required to scan remote `https://github.com/org/repo` URLs |
| **`sqlite3` CLI** | Optional | Required for live read-only DB queries when `SQLITE_DB_PATH` is set |
| **Docker** | Optional | Required only if containerizing a generated server |

Verify your environment at any time:

```bash
dart run packages/dev_mcp_cli/bin/dev_mcp.dart doctor
```

---

## 2. Installation

### Option A: One-Command Install (Recommended)

**macOS / Linux:**
```bash
./scripts/install.sh
```

**Windows (PowerShell):**
```powershell
.\scripts\install.ps1
```

This fetches dependencies, ensures the Flutter Web UI bundle exists at `apps/dev_mcp_web/build/web`, activates `dev-mcp` globally, and runs `dev-mcp doctor`.

> **Tip:** Make sure Dart's global pub bin directory is on your `PATH` (`~/.pub-cache/bin` on macOS/Linux, `%LOCALAPPDATA%\Pub\Cache\bin` on Windows). Whenever you pull updates to `dev-mcp-server`, re-run the installer script to refresh your global `dev-mcp` command.

### Option B: Run Directly Without Global Activation

Replace `dev-mcp` in any command below with:

```bash
dart run packages/dev_mcp_cli/bin/dev_mcp.dart <command>
```

---

## 3. Step-by-Step Workflow

### Step 1: Scan a Project First (`dev-mcp scan`)

Scan the included Express demo project (or any local path / Git URL):

```bash
dev-mcp scan examples/notes-api-express
```

You will see:
- **Detected Stacks & Architecture Hints** (e.g., `Node.js`, `Node/Express`, `DB Schema`, or `Flutter`, `Melos Monorepo`)
- **Required Stack Configurations** (`[OK]` / `[MISS]` / `[OPT]` checks for SDKs, CLI binaries, `.env.example`, etc.)
- **Environment Variable Names** (keys only — `.env` values are never read or stored)
- **Discovered Operations** classified as:
  - `Read-only` (`[x]` enabled by default)
  - `Write` (`[ ]` disabled by default)
  - `Destructive` (`[ ]` disabled by default, requires `{"confirm": true}` at runtime)

If your repo uses an undocumented or proprietary layout with no standard routes/scripts, `UniversalFallbackScanner` automatically synthesizes read-only baseline tools (`inspect_project_overview`, `inspect_repo_map`, `inspect_project_docs`).

Useful scan flags:
```bash
# Save full Capability Report JSON to a file
dev-mcp scan examples/notes-api-express --json -o capability-report.json

# Scan a remote GitHub/GitLab/Bitbucket repository
dev-mcp scan https://github.com/org/repo

# Always use secret-safe Gemini AI discovery on custom/unfamiliar stacks
dev-mcp scan /path/to/repo --ai-discover --gemini-key "$GEMINI_API_KEY"

# Automatically run AI discovery ONLY when GEMINI_API_KEY is set and no executable tools were found,
# and persist discovered operations into <project>/.dev-mcp/rules.yaml
dev-mcp scan /path/to/repo --auto-ai --save-rules
```

---

### Step 2: Review or Scaffold Structure (`dev-mcp init`)

If your project is **empty**, **unstructured**, or uses a stack/layout where few or no tools were auto-discovered (for example, a Flutter app without `melos.yaml` or a custom Go/Rust/Dart folder layout), `dev-mcp scan` prints **Suggested Structures** tailored to your tech stack.

1. **List available suggestions for your project:**
   ```bash
   dev-mcp init --list /path/to/your/project
   ```

2. **Preview without modifying anything (`--dry-run`):**
   ```bash
   dev-mcp init /path/to/your/project --template flutter-melos-monorepo --dry-run
   ```

3. **Apply safely (existing files are never overwritten):**
   ```bash
   # Option 1: Scaffold a stack architecture (e.g., Melos Monorepo or Feature-First Flutter)
   dev-mcp init /path/to/your/project --template flutter-melos-monorepo

   # Option 2: Non-invasive adapter (keeps existing folders untouched, adds .dev-mcp/rules.yaml)
   dev-mcp init /path/to/your/project --template non-invasive-rules

   # Option 3: Scaffold and immediately generate the MCP server
   dev-mcp init /path/to/your/project --template openapi-starter --generate
   ```

Available template IDs:
- `flutter-melos-monorepo` (Dart / Flutter monorepo with `melos.yaml`)
- `flutter-feature-first` (Flutter `lib/core/` + `lib/features/<name>/{data,domain,presentation}/` + `l10n.yaml` + `.dev-mcp/rules.yaml`)
- `flutter-layer-first` (Flutter `lib/{models,services,repositories,screens}/` + `.dev-mcp/rules.yaml`)
- `node-express-modular` (Node / Express under `src/modules/`)
- `python-fastapi-modular` (FastAPI `app/{routers,schemas,main.py}`)
- `openapi-starter` (Non-invasive root `openapi.yaml` contract)
- `non-invasive-rules` (Universal `.dev-mcp/rules.yaml` + `.env.example` adapter)

---

### Step 3: Review & Test Visually in the Studio UI (`dev-mcp ui`)

Launch the Flutter Web Studio UI on any project:

```bash
dev-mcp ui examples/notes-api-express
```

Inside the 4-tab UI you can:
1. **1. Capability Report:**
   - Inspect detected stacks, required configurations, and `.env` key audit.
   - If capabilities are missing or you want structure guidance, click **Preview & Create** on any suggested structure card.
   - Toggle operations on/off, apply presets (**Safe Defaults (Read-Only)**, **Enable Read + Write**), or edit tool names/descriptions.
   - Use **AI Discover** (secret-safe fallback), **Polish with AI** (rewrites tool descriptions with Gemini), or **Import OpenAPI** (paste YAML/JSON directly).
2. **2. Workflow Groups:**
   - Enable grouped task tools (for example `manage_notes`, `melos_workspace`, or `custom_rules`) instead of exposing dozens of raw endpoints.
3. **3. Generate & Configs:**
   - Set `BASE_URL` and optional `authHeaderName` / `authEnvVar` (e.g. `Authorization` / `API_TOKEN`).
   - Click **Generate MCP Server** to write `<project>/.dev-mcp/`.
   - Click **Run Smoke Test**, **Check Drift**, and **Audit MCP**.
   - Copy ready-to-paste JSON configs for **Claude Desktop**, **Cursor**, **VS Code**, **`AGENTS.md`**, and **Meta-MCP** (`dev-mcp mcp`).
4. **4. Inspector & Chat:**
   - Start the live `stdio` MCP bridge, invoke any tool with schema-driven forms, inspect JSON-RPC payloads, and test multi-turn tool chat (offline deterministic mode or with a Gemini API key).

---

### Step 4: Generate, Smoke-Test & Audit via CLI

Prefer the CLI? Generate directly into `<project>/.dev-mcp`:

```bash
# Safe defaults (read-only tools enabled)
dev-mcp generate examples/notes-api-express

# Include write operations and grouped workflow tools
dev-mcp generate examples/notes-api-express --include-write --grouped
```

Run the auto-generated smoke test (starts a local mock HTTP server, checks `initialize`, `tools/list`, disabled tools, confirmation guards, and every enabled tool):

```bash
dart run examples/notes-api-express/.dev-mcp/test/smoke_test.dart
```

Run the security & agent-ergonomics auditor against your generated server — or **any** external MCP server:

```bash
# Audit generated server in <project>/.dev-mcp
dev-mcp audit examples/notes-api-express

# Audit an external HTTP MCP endpoint (JSON output)
dev-mcp audit http://127.0.0.1:3333/mcp --json

# Audit any stdio MCP server and fail CI on medium+ findings
dev-mcp audit node path/to/mcp-server.js --strict
```

---

## 4. Running & Connecting the Generated MCP Server

Inside `<project>/.dev-mcp/`, `dev-mcp generate` creates a zero-dependency Dart MCP server with:
- **MCP Safety Annotations** (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`)
- **4 MCP Resources:** `project://profile`, `project://tree`, `project://env-keys`, `project://docs`
- **2 MCP Prompts:** `explore_project`, `extend_mcp_rules`
- **`AGENTS.md`:** Ready-to-use orientation guide for AI coding agents

### Run Standalone

```bash
# Stdio transport (used by Claude Desktop, Cursor, VS Code)
dart run /path/to/project/.dev-mcp/bin/server.dart

# HTTP transport (POST /mcp, GET /health)
dart run /path/to/project/.dev-mcp/bin/server.dart --http --port 3333
```

### Runtime Environment Variables

| Variable | Purpose |
| :--- | :--- |
| `BASE_URL` | Target API base URL for HTTP tools (overrides the scanned default) |
| `<authEnvVar>` | Auth header secret read from environment (never hardcoded in configs) |
| `SQLITE_DB_PATH` | Path to a `.db`/`.sqlite` file for live read-only `QUERY` execution via `sqlite3` |

### Connect to Claude Desktop, Cursor, or VS Code

Copy the generated JSON files directly from `<project>/.dev-mcp/configs/`:
- `claude_desktop_config.json`
- `cursor_mcp.json`
- `vscode_mcp.json`

Replace any placeholder like `<SET_YOUR_API_TOKEN>` with your local token/environment value.

---

## 5. Connecting AI Coding Agents to `dev-mcp mcp` (Meta-MCP)

Let your AI coding agent (Claude Code, Cursor, VS Code, Antigravity) inspect repositories, add custom `.dev-mcp/rules.yaml` operations, regenerate servers, run smoke tests, and audit servers autonomously:

```json
{
  "mcpServers": {
    "dev-mcp-control-plane": {
      "command": "dev-mcp",
      "args": ["mcp", "/path/to/your/project"]
    }
  }
}
```

See [API.md — Meta-MCP Control-Plane API](API.md#3-meta-mcp-control-plane-api-dev-mcp-mcp) for all 7 tool schemas.

---

## 6. Keeping Your MCP Server in Sync (`check` & `regenerate`)

Whenever your codebase routes, scripts, or schemas change:

```bash
# Fail CI (exit code 1) if API/capabilities drifted from capability-report.lock.json
dev-mcp check /path/to/project

# Re-scan and regenerate while preserving your enabled toggles & custom descriptions
dev-mcp regenerate /path/to/project
```

---

## 7. Next Reading

- [Full CLI & Scanner Reference](../README.md)
- [API Reference (REST, MCP JSON-RPC, Meta-MCP & Gemini)](API.md)
- [Frequently Asked Questions (FAQ)](FAQ.md)
- [Architecture & Safety Model](ARCHITECTURE.md)
- [Contributing Guide](../CONTRIBUTING.md)
- [Security Policy](../SECURITY.md)
