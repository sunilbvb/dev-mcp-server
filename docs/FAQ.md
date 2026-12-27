# Frequently Asked Questions (FAQ)

Everything you need to know about **dev-mcp-server**, how it scans projects safely, how generated MCP servers run, how to audit any MCP server, and how to troubleshoot common issues.

---

## General & Getting Started

### What is `dev-mcp-server`?
`dev-mcp-server` is a cross-platform CLI and Flutter Web Studio that scans any codebase, generates a **Capability Report** first (classifying every discovered operation as **Read-only**, **Write**, or **Destructive**), helps you scaffold safe structures if needed, and generates a standalone, zero-dependency Dart **Model Context Protocol (MCP)** server with smoke tests, MCP resources, prompts, `AGENTS.md`, drift detection, and IDE configs.

### Why "Capability Report First" instead of immediately exposing every route?
Blindly converting 200 endpoints—including `DELETE`, `/admin`, or mutating scripts—into MCP tools creates serious security risks and degrades LLM tool selection accuracy. `dev-mcp-server` lets you inspect risk reasons, source `file:line`, and required `.env` keys first, auto-enables only safe read-only operations, and lets you opt into write/destructive tools explicitly.

### Do I need Flutter installed to use `dev-mcp-server`?
No. Flutter is only required if you want to build or modify the optional Web Studio UI (`apps/dev_mcp_web`). All CLI commands (`scan`, `init`, `generate`, `check`, `regenerate`, `mcp`, `audit`, `doctor`, `build`) require only **Dart SDK `>= 3.10.0`**.

### Do generated MCP servers require Dart packages or internet access to install dependencies?
No. Every generated `bin/server.dart` uses only `dart:io`, `dart:convert`, and `dart:async` — **zero external runtime pub dependencies**. You can run it immediately with `dart run .dev-mcp/bin/server.dart` or compile it to a single native binary via `dart compile exe`.

### What operating systems are supported?
**macOS**, **Linux**, and **Windows** (with installer scripts `scripts/install.sh` and `scripts/install.ps1`). Cross-platform path handling and `runInShell: Platform.isWindows` are built into both the CLI and generated MCP servers.

---

## Supported Stacks, Fallback & Custom Rules

### Which tech stacks and input formats are supported out of the box?
- **Contracts & Schemas:** OpenAPI / Swagger (YAML/JSON), GraphQL SDL (`.graphql`, `.gql`), gRPC Protobuf (`.proto`), SQL DDL (`CREATE TABLE`), Prisma (`model`).
- **Node.js / TypeScript:** Express, Next.js (App Router & Pages API), NestJS, Fastify, Hono, Koa, `package.json` scripts.
- **Python:** FastAPI (with Pydantic body schemas & `Depends`), Flask, Django (`urls.py`), Click / Typer CLIs, standalone `argparse` / `__main__` scripts.
- **Dart / Flutter / Melos:** Melos monorepos (`melos.yaml`), single- and multi-package `pubspec.yaml`, `build_runner`, `l10n.yaml`, `shelf_router`, `GoRoute` / `AutoRoute`.
- **Go / Rust / JVM:** Go (Gin, Chi, Echo, `net/http`), Rust (Axum, Actix-web), Spring Boot (`@RestController`, `@*Mapping`).
- **Ruby / PHP / .NET / Elixir:** Ruby (Rails / Sinatra), PHP (Laravel / Symfony / Slim / `composer.json` scripts), C# / ASP.NET Core (Minimal APIs & Controllers), Elixir / Phoenix.
- **Task Runners & Infra:** `Makefile`, `justfile`, `Taskfile.yml`, root/`scripts/`/`bin/` shell scripts (`*.sh`), Docker Compose (`docker-compose.yml` / `compose.yml`).
- **Custom Layouts:** Declarative `.dev-mcp/rules.yaml` (explicit operations & regex extraction rules).

### What happens if my project uses an unsupported or completely custom/unstandardized stack?
Two layers kick in automatically:
1. **`UniversalFallbackScanner`** checks alternative frameworks (Fastify, Hono, Koa, Ruby, PHP, .NET, Elixir), GraphQL/Protobuf contracts, `justfile`/`Taskfile`/`*.sh`/Python scripts, and Docker Compose.
2. If zero operations are found in a non-empty folder, it **automatically synthesizes baseline read-only `INSPECT` tools**: `inspect_project_overview`, `inspect_repo_map`, and (if docs exist) `inspect_project_docs`.
3. From there, you can add explicit tools via `.dev-mcp/rules.yaml` (or `dev-mcp init --template non-invasive-rules`), use `--ai-discover` / `--auto-ai`, or connect an AI coding agent to `dev-mcp mcp` to register custom rules autonomously.

### Will `dev-mcp init` overwrite or delete my existing files?
**Never by default.** Every template preview marks existing files as `[SKIP]` and only writes missing files marked `[CREATE]`. You can always inspect the exact plan first with `dev-mcp init <path> --template <id> --dry-run`. (Overwriting only occurs via the HTTP API if you explicitly pass `"overwrite": true` to `POST /api/structure/apply`.)

### Can I scan a remote GitHub, GitLab, or Bitbucket repository without cloning it manually?
Yes. Pass the repository URL directly to `dev-mcp scan`, `dev-mcp ui`, or `POST /api/scan`:
```bash
dev-mcp scan https://github.com/org/repo
```
It performs a shallow clone (`git clone --depth 1`) into a temporary directory, scans it, and (for CLI `scan`) deletes the temp clone automatically afterward. This requires `git` on your `PATH`.

### Can I paste an OpenAPI spec instead of pointing to a folder?
Yes. In the Web Studio UI, click **Import OpenAPI** in the header bar, choose YAML or JSON, paste your spec, and click **Scan Spec**. Programmatically, call `POST /api/scan` with `specContent`, `specFormat`, and `projectName` (see [docs/API.md](API.md#13-scanning--report-management)).

---

## Security, Secrets & Safety Model

### Does `dev-mcp-server` read, store, or transmit my `.env` secret values?
**No.** `EnvScanner` reads **variable names only** (e.g., `NOTES_API_KEY`, `DATABASE_URL`) and flags whether each looks secret-like (`KEY`, `SECRET`, `TOKEN`, `PASS`, `PWD`, `AUTH`, `CREDENTIAL`, `PRIVATE`, `DSN`, `DATABASE_URL`). Values after `=` are never stored, logged, or placed in reports or generated configs.

### What gets sent to Google Gemini when I use AI features (`--ai-discover`, `--auto-ai`, Polish, Chat)?
- **AI features are strictly opt-in** (never called unless you supply a Gemini API key or set `GEMINI_API_KEY` with `--ai-discover` / `--auto-ai`).
- **AI Discover** sends a secret-safe snapshot (file tree up to 150 files + truncated snippets of non-secret manifests/entrypoints/routes up to 24,000 characters). It explicitly excludes `.env`, `.env.local*`, `.env.prod*`, `.pem`, `.key`, `.p12`, `.pfx`, `.jks`, `.keystore`, `.tfvars`, `id_rsa*`, and any filename containing `secret` or `credential`.
- **Polish with AI** sends only operation IDs, HTTP methods, paths, summaries, and group names/descriptions.
- **Chat with Gemini** sends your chat messages, enabled tool schemas, and the tool responses returned by your local MCP bridge.

### How does the confirmation guard protect destructive tools?
Operations classified as `Destructive` (e.g., `DELETE` endpoints, `/admin`, `/internal`, `/system`, `/debug`, `/sudo` prefixes, or names matching `delete`, `remove`, `destroy`, `drop`, `purge`, `truncate`, `reset`, `wipe`, `revoke`) start **disabled** and have `requiresConfirmation: true`. Even after you enable them, the generated server refuses to execute them unless the caller passes `{"confirm": true}` explicitly — and the auto-generated `smoke_test.dart` verifies this guard!

### How are API keys passed to target APIs at runtime?
In generated IDE configs (`claude_desktop_config.json`, `cursor_mcp.json`, `vscode_mcp.json`), secrets are written as placeholders like `<SET_YOUR_API_TOKEN>`. At runtime, the generated `bin/server.dart` reads `Platform.environment[authEnvVar]` and attaches it as the configured `authHeaderName` header.

### How safe are generated `QUERY` database tools?
Generated `QUERY` tools are read-only by design:
- Filter parameter names must match scanned table column names and strict identifier regex `^[A-Za-z_][A-Za-z0-9_]*$`.
- When `SQLITE_DB_PATH` is set and `sqlite3` is installed, queries run with `sqlite3 -json -readonly`.
- When `SQLITE_DB_PATH` is unset, the tool safely returns the parameterized SQL preview and column metadata without touching any database.
- `limit` is clamped to `1..200` (default `25`).

---

## Generated MCP Servers, Resources & Prompts

### What files does `dev-mcp generate` create?
Inside `<project>/.dev-mcp/` (or your custom `--out` directory):
- `bin/server.dart` — standalone zero-dependency MCP server (`stdio` + `--http`).
- `test/smoke_test.dart` — automated test verifying `initialize`, `tools/list`, disabled tools, confirmation guards, and every enabled tool.
- `pubspec.yaml` — Dart package manifest for the generated server.
- `capability-report.json` — current report state (preserves your toggles across `regenerate`).
- `capability-report.lock.json` — baseline snapshot used by `dev-mcp check` for drift detection.
- `configs/claude_desktop_config.json`, `configs/cursor_mcp.json`, `configs/vscode_mcp.json` — ready-to-paste IDE configs.
- `Dockerfile` — multi-stage build compiling `bin/server.dart` into a native Linux binary on port `3333`.
- `README.md` — quickstart & stack prerequisites for the generated server.
- `AGENTS.md` — tailored guide for AI coding agents listing resources, enabled tools, and how to extend `.dev-mcp/rules.yaml`.

### What MCP Resources and Prompts does every generated server expose?
Every generated server automatically exposes:
- **4 Resources** (`resources/list`, `resources/read`):
  - `project://profile` (JSON: detected stacks, architecture hints, packages, config readiness)
  - `project://tree` (JSON: secret-safe file tree, extensions, entrypoints, configs)
  - `project://env-keys` (JSON: `.env` variable names only, never values)
  - `project://docs` (Markdown: README & `docs/*.md` excerpts)
- **2 Prompts** (`prompts/list`, `prompts/get`):
  - `explore_project` (orients an agent using resources and read-only tools)
  - `extend_mcp_rules` (walks an agent through adding custom rules to `.dev-mcp/rules.yaml` and regenerating)

### What are MCP tool `annotations` and why do they matter?
Every tool returned by `tools/list` includes MCP annotations: `readOnlyHint`, `destructiveHint`, `idempotentHint`, and `openWorldHint`. Compliant MCP clients use these hints to auto-approve safe read-only lookups while prompting users for confirmation before destructive operations.

### What is the difference between raw endpoint tools and grouped workflow tools (`--grouped`)?
- **Raw endpoint mode (default):** Exposes one MCP tool per enabled operation (e.g., `get_notes`, `post_notes`, `delete_notes_by_id`). Best when you have a small number of tools (`< 20`).
- **Grouped workflow mode (`--grouped`):** Collapses related operations into resource-level task tools (e.g., `manage_notes`, `melos_workspace`, `flutter_toolchain`, `custom_rules`) taking an `action` enum parameter. Dramatically reduces `tools/list` context token overhead and improves model tool selection on large APIs.

### How do I run a generated server over HTTP instead of `stdio`?
```bash
dart run /path/to/project/.dev-mcp/bin/server.dart --http --port 3333
```
It exposes `POST /mcp` (JSON-RPC 2.0) and `GET /health` (returning `missingEnvVars` and `missingExecutables` preflight checks).

### How do CLI tools work in monorepos (like Melos)?
Each CLI tool stores a relative `workingDirectory` in its metadata (e.g., `packages/core`). When invoked, `bin/server.dart` executes the command inside that exact package directory rather than assuming the repo root. You can also pass `{"dryRun": true}` to preview the exact executable, args, and working directory without running anything.

---

## Meta-MCP Server (`dev-mcp mcp`) & AI Coding Agents

### What is `dev-mcp mcp` (the Meta-MCP control plane)?
Running `dev-mcp mcp [project-path]` runs **`dev-mcp-server` itself** as an MCP server over `stdio` (`dev-mcp-control-plane`). Instead of manually editing YAML or running CLI commands, AI coding agents like Claude Code, Cursor, VS Code, or Antigravity can call 7 built-in tools:
`scan_project`, `scaffold_structure`, `register_custom_rule`, `generate_mcp_server`, `check_mcp_drift`, `run_mcp_smoke_test`, and `audit_mcp_server`.

### How does that help with undocumented or proprietary frameworks?
Connect your coding agent to `dev-mcp mcp`. The agent calls `scan_project`, reads the secret-safe overview and source files, registers custom HTTP/CLI tools via `register_custom_rule` (saved safely into `.dev-mcp/rules.yaml` and classified by `SafetyClassifier`), regenerates the server, runs `run_mcp_smoke_test`, and validates it with `audit_mcp_server` — all without modifying your application's source code.

---

## Security & Ergonomics Auditor (`dev-mcp audit`)

### What does `dev-mcp audit` check?
`dev-mcp audit` connects to **any** MCP server (your generated `.dev-mcp/` server, an external `http://` / `https://` `/mcp` endpoint, or any `stdio` command like `node server.js` or `python3 server.py`), fetches `initialize`, `tools/list`, `resources/list`, and `prompts/list`, estimates context token usage, and scores the server from **0 to 100** checking for:
- Prompt-injection patterns in descriptions or parameter schemas (`high`, `-25`)
- Arbitrary shell/code/SQL execution tools without confirmation guards (`high`, `-25`)
- Destructive tools without a `confirm` / `confirmed` / `force` guard (`high`, `-25`)
- Destructive tools where `annotations.destructiveHint` is not `true` (`high`, `-25`)
- Missing `readOnlyHint` / `destructiveHint` annotations (`medium`, `-10`)
- Secret-like parameter names (`password`, `api_key`, `access_token`, etc.) in tool arguments (`medium`, `-10`)
- Context token bloat (`> 25` tools or `> 6000` estimated tokens) (`medium`, `-10`)
- Zero exposed tools (`medium`, `-10`)
- Empty or overly short (`< 8` chars) tool descriptions (`low`, `-3`)
- Missing MCP resources (`info`, `0`)

### What exit codes does `dev-mcp audit` return for CI?
- `0`: No high-severity findings (and no medium findings when `--strict` is passed).
- `1`: One or more `high` severity findings (or `medium`+ when `--strict` is set).
- `2`: Default directory passed, but no generated `.dev-mcp/bin/server.dart` was found.

---

## Studio UI, AI Discovery, Drift & CI/CD

### What is the difference between `--ai-discover` and `--auto-ai`?
- **`--ai-discover`**: Always calls Gemini AI discovery (fails with exit code `64` if no key is provided via `--gemini-key` or `GEMINI_API_KEY`).
- **`--auto-ai`**: Only calls Gemini if `GEMINI_API_KEY` (or `--gemini-key`) is set **and** deterministic scanners found no executable HTTP/CLI/DB tools (only baseline `INSPECT` tools or nothing). Otherwise it runs completely offline.
- Add **`--save-rules`** to persist AI-discovered tools into `<project>/.dev-mcp/rules.yaml` so future offline scans pick them up deterministically!

### Can I test tools in the Chat tab without an API key?
Yes. When no Gemini API key is entered, the Inspector & Chat tab runs in **offline deterministic mode**:
- Natural language messages match the closest tool by keyword scoring and infer simple arguments (e.g., `limit=5` or `#42`).
- Explicit slash syntax works directly: `/call get_notes {"limit": 5}`.

### How does drift detection (`dev-mcp check`) work with `dev-mcp regenerate`?
1. `dev-mcp generate` writes `capability-report.lock.json` containing each operation's fingerprint (method, normalized path, and parameters).
2. In CI, `dev-mcp check` re-scans the repo and compares against the lockfile, exiting **`1`** if any operation was added, removed, or modified (and **`0`** if clean, **`2`** if no lockfile exists).
3. When drift occurs, run `dev-mcp regenerate` to update the server and lockfile while **preserving** your custom enabled toggles, renamed tool names, edited descriptions, and confirmation guard settings.

---

## Troubleshooting

### `dev-mcp: command not found` after running `install.sh` / `install.ps1`
Ensure Dart's global pub bin directory is on your `PATH`:
- **macOS / Linux:** `export PATH="$PATH:$HOME/.pub-cache/bin"`
- **Windows:** add `%LOCALAPPDATA%\Pub\Cache\bin` to your user `Path` environment variable.
You can always run directly without global activation:
```bash
dart run packages/dev_mcp_cli/bin/dev_mcp.dart <command>
```

### The Web UI shows "Flutter Web bundle was not built yet"
Run `flutter build web` inside `apps/dev_mcp_web`, or run `dev-mcp ui --web-dir /path/to/built/web` (or set `DEV_MCP_WEB_DIR`). Run `dev-mcp doctor` to verify whether the bundle is detected.

### My generated MCP server logs `[<name> preflight] Missing env vars` or `Missing CLI binaries on PATH`
This is a helpful startup warning written to `stderr` (so it never corrupts `stdio` JSON-RPC on `stdout`). Either export the missing environment variable (e.g., `export API_TOKEN=...`) or install the missing CLI tool (`flutter`, `melos`, `npm`, `python3`, etc.). Under `--http`, `GET /health` reports the exact same lists.

### `QUERY` tools return `"executed": false` instead of live database rows
Live read-only row execution activates when both conditions are met:
1. The `SQLITE_DB_PATH` environment variable points to an existing `.db`/`.sqlite` file.
2. The `sqlite3` CLI binary is available on your `PATH`.
Otherwise, the tool safely returns the parameterized SQL query preview and table metadata.

### `git clone failed` when scanning a GitHub URL
Ensure `git` is installed (`dev-mcp doctor`), the repository URL is public or accessible with your local git credentials, and you have network connectivity.

### Still stuck?
- Check [API.md](API.md) for exact HTTP and JSON-RPC payloads.
- Check [GETTING_STARTED.md](GETTING_STARTED.md) for step-by-step walkthroughs.
- Check [ARCHITECTURE.md](ARCHITECTURE.md) for how scanners, safety classification, and generation fit together.
