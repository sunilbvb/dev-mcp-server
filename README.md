# dev-mcp-server

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Import any project, review its Capability Report first, and safely generate, audit, + test an MCP server** — built with **Dart** and **Flutter Web**.

Instead of blindly turning 200 endpoints (including `DELETE` and `/admin` routes) into raw MCP tools, `dev-mcp-server` detects your tech stack and required configurations first, shows you exactly what an AI agent *could* do, applies safe defaults, suggests and safely scaffolds MCP-ready project structures when needed, groups related endpoints into task-focused workflow tools, exposes secret-safe MCP resources & prompts, audits any MCP server for security/ergonomics issues, and lets you test everything in a live Inspector & Chat UI before shipping.

---

## Key Features

- **Capability Report First:** Lists every discovered operation classified as **Read-only**, **Write**, or **Destructive**, with risk reasons, MCP safety annotations, and source `file:line`.
- **Safe by Default:** Auto-enables read-only operations (`GET`, `HEAD`, `OPTIONS`, `QUERY`, `INSPECT`, and read-only CLI checks); keeps write and destructive routes disabled until you opt in, with explicit `{"confirm": true}` runtime guards.
- **Secret-Safe `.env` Audit:** Reads environment variable **names only** (`NOTES_API_KEY`, `PORT`) — never reads, stores, or transmits secret values.
- **Polyglot Stack Detection & Universal Fallback Scanners:** Detects workspace topology and scans **OpenAPI (YAML/JSON)**, **Node.js / Express / Fastify / Hono / Koa**, **Next.js**, **NestJS**, **Python / FastAPI / Flask / Django**, **Go**, **Rust**, **Spring Boot**, **Ruby (Rails/Sinatra)**, **PHP (Laravel/Symfony/Slim + composer scripts)**, **C# / ASP.NET Core**, **Elixir / Phoenix**, **Dart / Flutter / Melos monorepos**, **GraphQL SDL**, **gRPC Protobuf**, **CLI & task scripts (`package.json`, `Makefile`, `justfile`, `Taskfile.yml`, `*.sh`, Click/Typer/argparse)**, **Docker Compose**, **DB schemas (`.sql`, `.prisma`)**, and declarative **`.dev-mcp/rules.yaml`**. For completely undocumented/proprietary stacks, automatically synthesizes baseline read-only `INSPECT` tools (`inspect_project_overview`, `inspect_repo_map`, `inspect_project_docs`).
- **Stack Readiness & Safe Structure Scaffolding (`dev-mcp init`):** Reports detected stacks, architecture hints, workspace packages, and missing/satisfied prerequisites; suggests stack-specific templates or non-invasive `.dev-mcp/rules.yaml` adapters, previews `CREATE` vs `SKIP` actions without overwriting existing files, and re-scans automatically.
- **Optional Secret-Safe AI Discovery (`--ai-discover` / `--auto-ai` / `--save-rules`):** Optionally uses Gemini on file paths and non-secret manifests (never `.env`, keys, or `*secret*`/`*credential*` files) to propose capabilities—still gated by `SafetyClassifier` and the Capability Report review. `--save-rules` persists discovered tools to `.dev-mcp/rules.yaml`.
- **Meta-MCP Control Plane (`dev-mcp mcp`):** Runs `dev-mcp-server` itself as a `stdio` MCP server (`dev-mcp-control-plane`) exposing 7 tools (`scan_project`, `scaffold_structure`, `register_custom_rule`, `generate_mcp_server`, `check_mcp_drift`, `run_mcp_smoke_test`, `audit_mcp_server`) so AI coding agents can inspect, extend, regenerate, and test MCP servers autonomously.
- **MCP Security & Ergonomics Auditor (`dev-mcp audit`):** Connects to any generated or external MCP server (`stdio` command or HTTP `/mcp` URL), estimates context token usage, and scores it `0–100` for prompt-injection wording, unguarded shell/destructive tools, missing/mismatched `annotations`, secret-like arguments, weak descriptions, and token bloat.
- **MCP Resources, Prompts, Annotations & `AGENTS.md`:** Every generated server exposes `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`), 4 built-in resources (`project://profile`, `project://tree`, `project://env-keys`, `project://docs`), 2 prompts (`explore_project`, `extend_mcp_rules`), and a tailored `AGENTS.md` guide.
- **Workflow Tool Grouping:** Collapses raw endpoints into task tools like `manage_notes`, `melos_workspace`, `flutter_toolchain`, or `custom_rules` so models pick tools reliably.
- **Local Path, GitHub URL, or OpenAPI Paste:** Scan a local folder, pass `https://github.com/org/repo` (or GitLab/Bitbucket/`.git`), or paste an OpenAPI spec directly in the UI.
- **Built-in Smoke Tests, Inspector & Multi-Turn Chat:** Generates a runnable Dart MCP server (`stdio` + `--http`) with startup preflight checks, live read-only SQLite execution (`SQLITE_DB_PATH`), per-package monorepo `workingDirectory` support, and a `smoke_test.dart` that verifies every enabled tool and confirmation guard.
- **Drift Detection (`check` / `regenerate`):** Flags codebase drift in CI without overwriting your custom tool toggles or descriptions.
- **One-Step Configs:** Exports ready-to-paste configs for **Claude Desktop**, **Cursor**, **VS Code**, **Meta-MCP (`dev-mcp mcp`)**, **Docker**, and **GitHub Actions**.

---

## Cross-Platform Support & Prerequisites

`dev-mcp-server` runs on **macOS**, **Linux**, and **Windows**.

| Software | Required? | Purpose | Install |
| :--- | :--- | :--- | :--- |
| **Dart SDK `>= 3.10.0`** | **Required** | Runs `dev_mcp_core`, `dev_mcp_cli`, and generated MCP servers | [dart.dev/get-dart](https://dart.dev/get-dart) (`brew install dart`, `winget install Google.DartSDK`) |
| **Git** | Optional | Required when scanning remote GitHub/GitLab/Bitbucket URLs | [git-scm.com](https://git-scm.com/) |
| **Flutter SDK** | Required for Web UI | Used automatically by `install.sh` / `install.ps1` to build `apps/dev_mcp_web` (not needed for CLI-only usage) | [docs.flutter.dev](https://docs.flutter.dev/get-started/install) |
| **`sqlite3` CLI** | Optional | Enables live read-only row execution for `QUERY` tools when `SQLITE_DB_PATH` is set | Preinstalled on macOS; [sqlite.org](https://www.sqlite.org/) |
| **Docker** | Optional | Only needed if containerizing the generated MCP server | [docker.com](https://www.docker.com/) |

> **Generated MCP servers are pure Dart** (`dart:io` + `dart:convert` + `dart:async`) with zero external pub dependencies — they run immediately on macOS, Linux, and Windows or compile to a single native executable via `dart compile exe`.

---

## 60-Second Quick Start

### Option A: One-Command Setup (Recommended)

**macOS / Linux:**
```bash
./scripts/install.sh
```

**Windows (PowerShell):**
```powershell
.\scripts\install.ps1
```

This checks your toolchain (`dev-mcp doctor`), fetches package dependencies, ensures the Flutter Web UI bundle is ready, and activates `dev-mcp` globally.

Then launch the Studio UI on the included Notes demo project:
```bash
dev-mcp ui examples/notes-api-express
```

### Option B: Run Directly Without Installing Globally

```bash
# Check environment prerequisites
dart run packages/dev_mcp_cli/bin/dev_mcp.dart doctor

# Launch Flutter Web Capability Report & Inspector UI
dart run packages/dev_mcp_cli/bin/dev_mcp.dart ui examples/notes-api-express
```

---

## Supported Tech Stacks & Scanners

| Stack / Input | What Is Detected | Extracted Capabilities |
| :--- | :--- | :--- |
| **OpenAPI / Swagger** | `*openapi*.{yaml,yml,json}`, `*swagger*.{yaml,yml,json}` | Typed HTTP endpoints, `$ref` body schemas, path/query/header params, base URL |
| **Node.js / Express** | `app.*` / `router.*` in `.js`, `.ts`, `.mjs`, `.cjs` | Mounted router paths, query/body params, auth middleware hints, `.listen()` port |
| **Fastify / Hono / Koa** | `fastify.*`, `hono.*`, `koa.*` route calls | HTTP route endpoints & path params |
| **Next.js** | `app/**/route.{ts,tsx,js,jsx}`, `pages/api/**` | App Router HTTP handlers (`GET`–`OPTIONS`) & Pages API routes, dynamic `[id]` params |
| **NestJS** | `@Controller(...)` + `@Get` / `@Post` / `@Put` / `@Patch` / `@Delete` | Prefixed controller endpoints & path parameters |
| **Python / FastAPI** | `@app.*` / `@router.*`, `APIRouter`, `BaseModel` | Routes, Pydantic body schemas, query/path params, `Depends(...)` auth hints |
| **Python Flask / Django** | `@app.route`, `@bp.get/post/...`, `urls.py` `path()`/`re_path()` | Flask HTTP methods & Django URL patterns |
| **Go** | `go.mod`, `r.GET/POST/...`, `http.HandleFunc(...)` | Gin/Chi/Echo/`net/http` routes |
| **Rust** | `Cargo.toml`, `#[get/post/...]`, `.route("...", get(...))` | Actix-web & Axum route handlers |
| **JVM / Spring Boot** | `pom.xml`, `build.gradle*`, `@RestController`, `@*Mapping` | Class `@RequestMapping` prefixes + method mappings |
| **Ruby (Rails / Sinatra)** | `Gemfile`, `routes.rb`, `Sinatra` route DSL | Explicit HTTP verbs & expanded REST `resources :name` routes |
| **PHP (Laravel / Symfony / Slim)** | `composer.json`, `artisan`, `Route::*`, `#[Route(...)]`, `$app->*` | HTTP routes, REST `apiResource`/`resource`, & `composer.json` scripts |
| **C# / ASP.NET Core** | `.csproj`/`.sln`, `.MapGet/.MapPost/...`, `[Route]` + `[Http*]` | Minimal API & Controller endpoints |
| **Elixir / Phoenix** | `mix.exs`, `Phoenix.Router` | Explicit HTTP verbs & expanded `resources` routes |
| **Dart / Flutter / Melos** | `melos.yaml`, `pubspec.yaml` (monorepo & single-package), `l10n.yaml` | `melos_list_packages` (`INSPECT`), `melos run <script>`, per-package `dart`/`flutter` `analyze` & `test`, `build_runner`, `flutter gen-l10n`, `shelf_router` HTTP routes, `GoRoute`/`AutoRoute` (`flutter_list_routes` `INSPECT`) |
| **GraphQL SDL** | `*.graphql`, `*.gql` | `Query` & `Mutation` tools (`graphql_<field>`) + `graphql_list_operations` (`INSPECT`) |
| **gRPC / Protobuf** | `*.proto` | `grpc_list_services` (`INSPECT`) listing services and RPC signatures |
| **CLI & Task Runners** | `package.json` `scripts`, `Makefile`, `justfile`, `Taskfile.yml`, `*.sh`, Python Click/Typer/argparse | `CLI` tools (read-only checks auto-enabled; mutating scripts opt-in; `dryRun` supported) |
| **Docker Compose** | `docker-compose.{yml,yaml}`, `compose.{yml,yaml}` | `docker_list_services` (`INSPECT`) listing services & exposed ports |
| **Database Schemas** | `.sql` (`CREATE TABLE`) & `.prisma` (`model`) | Read-only `QUERY` tools with `filter_<column>` & `limit` parameters |
| **Custom Rules** | `.dev-mcp/rules.yaml` | Explicit `operations:` (`cli` / `http`) & regex/glob `rules:` for any custom layout |
| **Generic Fallback** | Any non-empty unstandardized codebase | Automatic `inspect_project_overview`, `inspect_repo_map`, and `inspect_project_docs` (`INSPECT`) |
| **Environment Keys** | `.env*` files | Variable **names only** + secret-like tagging (`*_KEY`, `*_TOKEN`, etc.) |

---

## Stack Readiness & Structure Templates (`dev-mcp init`)

When scanning any directory (including Flutter/Melos apps or empty/unsupported repositories), `dev-mcp` builds a `ProjectProfile` containing:
- **Detected stacks & architecture hints** (`melos-monorepo`, `feature-first`, `clean-architecture`, `layer-first`, `riverpod`, `bloc`, `go_router`, `auto_route`, `nextjs-app-router`, `nestjs-modular`, `prisma`, `docker-compose`, `shell-or-task-scripts`, `unstandardized-layout`, etc.)
- **Workspace packages** (every nested `pubspec.yaml` or `package.json`)
- **Required Stack Configurations** (SDKs, `melos`/`flutter`/`node`/`python3` binaries on `PATH`, `analysis_options.yaml`, `.env.example`, `.dev-mcp/rules.yaml`)
- **Suggested Structures** tailored to the detected stack:

| Template ID | Target Stack | Non-Invasive? | What It Scaffolds |
| :--- | :--- | :--- | :--- |
| `flutter-melos-monorepo` | Dart / Flutter | No | `melos.yaml` (`analyze`, `test`, `format` scripts), `analysis_options.yaml`, `apps/`, `packages/<name>_core/`, `.env.example` |
| `flutter-feature-first` | Flutter | No | `lib/core/config/app_config.dart`, `lib/features/home/{data,domain,presentation}/`, `l10n.yaml`, `analysis_options.yaml`, `.env.example`, `.dev-mcp/rules.yaml` |
| `flutter-layer-first` | Flutter | No | `lib/{models,services,repositories,screens}/`, `analysis_options.yaml`, `.env.example`, `.dev-mcp/rules.yaml` |
| `node-express-modular` | Node.js / TS | No | `package.json`, `src/modules/health/health.routes.js`, `src/index.js`, `.env.example` |
| `python-fastapi-modular` | Python | No | `requirements.txt`, `app/{main.py,routers/health.py,schemas/health.py}`, `.env.example` |
| `openapi-starter` | Any Backend | Yes | Root `openapi.yaml` contract + `.env.example` without altering source code |
| `non-invasive-rules` | Universal | Yes | `.dev-mcp/rules.yaml` + `.env.example` leaving your existing folders untouched |

> `StructureScaffolder` **never overwrites existing files** by default—existing files are marked `SKIP` in previews and preserved on disk.

---

## Custom Rules Format (`.dev-mcp/rules.yaml`)

Drop a `.dev-mcp/rules.yaml` file in any project (or scaffold one via `dev-mcp init --template non-invasive-rules`, or let an AI agent register rules via `dev-mcp mcp`) to expose custom operations without modifying your source tree:

```yaml
# Explicit tools
operations:
  - kind: cli              # cli | http
    toolName: git_status_check
    summary: Inspect git working tree status
    description: Runs git status --short in the repository root
    safety: readOnly       # readOnly | write | destructive
    executable: git
    args: [status, --short]
    workingDirectory: .    # optional relative package directory

  - kind: http
    toolName: get_health
    method: GET
    path: /health
    safety: readOnly
    parameters:
      - name: verbose
        location: query    # path | query | body | header
        type: boolean
        required: false

# Regex/glob extraction rules across project files
rules:
  - kind: http             # http | cli
    pathContains: controllers/
    extensions: [.go, .ts, .dart]
    pattern: 'Route\("(?<method>GET|POST)",\s*"(?<path>[^"]+)"\)'
```

---

## Generated MCP Server Runtime (`<project>/.dev-mcp`)

Running `dev-mcp generate` produces a standalone Dart package:
- **`bin/server.dart`**:
  - **Transports:** `stdio` (default) or HTTP (`--http --port 3333`, exposing `POST /mcp` and `GET /health`).
  - **Preflight Checks:** Logs missing `requiredEnvVars` and `requiredExecutables` to `stderr` on startup and returns them in `GET /health`.
  - **MCP Safety Annotations:** Every tool emits `readOnlyHint`, `destructiveHint`, `idempotentHint`, and `openWorldHint`.
  - **MCP Resources (`resources/list`, `resources/read`):** `project://profile`, `project://tree`, `project://env-keys`, `project://docs`.
  - **MCP Prompts (`prompts/list`, `prompts/get`):** `explore_project`, `extend_mcp_rules`.
  - **Execution Engines:**
    - `HTTP`: Calls `BASE_URL` (default from scan or `BASE_URL` env var), attaching `authHeaderName` from `Platform.environment[authEnvVar]`.
    - `CLI`: Runs `executable` + `baseArgs` in the tool's `workingDirectory` (monorepo package-aware), supporting `{"dryRun": true}`.
    - `QUERY`: Validates column names against the scanned table schema and executes live read-only `sqlite3 -json -readonly` queries when `SQLITE_DB_PATH` points to an existing `.db` file (or returns parameterized SQL + metadata when unset).
    - `INSPECT`: Returns embedded read-only project/workspace metadata.
- **`test/smoke_test.dart`**: Exercises `initialize`, `tools/list`, disabled-tool checks, confirmation guards on destructive tools, and calls every enabled tool.
- **`AGENTS.md`**: AI coding agent guide documenting available resources, enabled tools, and how to extend `.dev-mcp/rules.yaml`.
- **`capability-report.json` & `capability-report.lock.json`**: Report state and drift baseline.
- **`configs/`**: Ready-to-paste `claude_desktop_config.json`, `cursor_mcp.json`, and `vscode_mcp.json`, plus `Dockerfile` and `README.md`.

---

## Meta-MCP Control Plane (`dev-mcp mcp`)

Run `dev-mcp-server` itself as an MCP server over `stdio` so Claude Code, Cursor, VS Code, or Antigravity can inspect repositories, register custom `.dev-mcp/rules.yaml` tools, generate servers, check drift, run smoke tests, and audit any MCP server:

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

Exposed tools: `scan_project`, `scaffold_structure`, `register_custom_rule`, `generate_mcp_server`, `check_mcp_drift`, `run_mcp_smoke_test`, `audit_mcp_server`. See [docs/API.md](docs/API.md#3-meta-mcp-control-plane-api-dev-mcp-mcp) for full schemas.

---

## CLI Reference

```bash
# Scan a local folder or GitHub/GitLab/Bitbucket repository (+ stack diagnostics & structure suggestions)
dev-mcp scan examples/notes-api-express
dev-mcp scan https://github.com/org/repo
dev-mcp scan . --json -o capability-report.json
dev-mcp scan . --ai-discover --gemini-key "$GEMINI_API_KEY"
dev-mcp scan . --auto-ai --save-rules   # Uses Gemini only if GEMINI_API_KEY is set and no executable tools found

# List, preview (dry-run), or scaffold an MCP-ready structure / .dev-mcp/rules.yaml
dev-mcp init --list /path/to/project
dev-mcp init /path/to/project --template flutter-melos-monorepo --dry-run
dev-mcp init /path/to/project --template non-invasive-rules --generate

# Generate standalone MCP server + smoke test + AGENTS.md + IDE configs in <project>/.dev-mcp
dev-mcp generate examples/notes-api-express
dev-mcp generate examples/notes-api-express --grouped --include-write --out /custom/dir
dev-mcp generate --report capability-report.json
dev-mcp generate . --auto-ai --save-rules

# Run the auto-generated smoke test (tests every enabled tool + confirmation guards)
dart run examples/notes-api-express/.dev-mcp/test/smoke_test.dart

# Security & agent-ergonomics audit for any MCP server (generated dir, HTTP URL, or stdio command)
dev-mcp audit examples/notes-api-express
dev-mcp audit http://127.0.0.1:3333/mcp --json
dev-mcp audit node path/to/server.js --strict

# Run dev-mcp itself as a Meta-MCP stdio server for AI coding agents
dev-mcp mcp /path/to/project

# Detect API drift in CI (exits 1 if codebase changed since generation)
dev-mcp check examples/notes-api-express [--mcp-dir path]

# Re-scan and regenerate while preserving your enabled toggles & custom descriptions
dev-mcp regenerate examples/notes-api-express [--mcp-dir path]

# Launch the Flutter Web Capability Report, Structure Scaffolder & Inspector UI
dev-mcp ui examples/notes-api-express [--port 4173] [--web-dir path] [--no-open]

# Check environment prerequisites
dev-mcp doctor

# Compile a standalone native executable (build/dev-mcp or build/dev-mcp.exe)
dev-mcp build [--out path]
```

---

## Documentation & Community

- [Getting Started Guide](docs/GETTING_STARTED.md)
- [API Reference (Local REST, MCP JSON-RPC, Meta-MCP & Gemini)](docs/API.md)
- [Frequently Asked Questions (FAQ)](docs/FAQ.md)
- [Architecture & Safety Model](docs/ARCHITECTURE.md)
- [Web Studio UI Guide](apps/dev_mcp_web/README.md)
- [Contributing Guide](CONTRIBUTING.md)
- [Security Policy](SECURITY.md)
- [Code of Conduct](CODE_OF_CONDUCT.md)
- [MIT License](LICENSE)

---

## Running Tests

```bash
cd packages/dev_mcp_core && dart analyze && dart test
cd ../dev_mcp_cli && dart analyze && dart test
cd ../../apps/dev_mcp_web && flutter analyze && flutter test
```
