# API Reference

This document covers **every HTTP, JSON-RPC 2.0 (MCP), and external API** used by or exposed from `dev-mcp-server`, including exact URLs, methods, headers, request payloads, response payloads, and error codes.

---

## Table of Contents

1. [Local Studio Backend API (`dev-mcp ui`)](#1-local-studio-backend-api-dev-mcp-ui)
   - [Base URL, Headers & Error Format](#11-base-url-headers--error-format)
   - [Health & State](#12-health--state)
   - [Scanning & Report Management](#13-scanning--report-management)
   - [Structure Preview & Scaffolding](#14-structure-preview--scaffolding)
   - [AI Discovery & Description Polishing](#15-ai-discovery--description-polishing)
   - [Generation, Drift Check, Smoke Test & Audit](#16-generation-drift-check-smoke-test--audit)
   - [Live MCP Bridge & Chat](#17-live-mcp-bridge--chat)
   - [Static Web UI & Fallback](#18-static-web-ui--fallback)
2. [Generated MCP Server API (`bin/server.dart`)](#2-generated-mcp-server-api-binserverdart)
   - [Transports, Headers & Preflight](#21-transports-headers--preflight)
   - [HTTP Endpoints (`--http`)](#22-http-endpoints---http)
   - [MCP JSON-RPC 2.0 Methods](#23-mcp-json-rpc-20-methods)
   - [Tool Execution Response Shapes](#24-tool-execution-response-shapes)
   - [JSON-RPC Error Codes](#25-json-rpc-error-codes)
3. [Meta-MCP Control-Plane API (`dev-mcp mcp`)](#3-meta-mcp-control-plane-api-dev-mcp-mcp)
   - [Transport & Core Methods](#31-transport--core-methods)
   - [Control-Plane Tools](#32-control-plane-tools)
4. [Outbound External APIs](#4-outbound-external-apis)
   - [Google Gemini API (`generateContent`)](#41-google-gemini-api-generatecontent)
   - [Target Project Upstream HTTP API](#42-target-project-upstream-http-api)
5. [Shared Data Models Reference](#5-shared-data-models-reference)

---

## 1. Local Studio Backend API (`dev-mcp ui`)

When you run `dev-mcp ui [project-path]`, a local `shelf` HTTP server starts on loopback (`127.0.0.1`, default port `4173`). It powers the Flutter Web Studio UI and proxies calls to a live `stdio` MCP bridge.

### 1.1 Base URL, Headers & Error Format

- **Default Base URL:** `http://127.0.0.1:4173` (configurable via `--port <port>`)
- **Authentication:** None (bound strictly to `127.0.0.1` loopback)

#### Standard Request Headers (for `POST` / `PUT` endpoints)
```http
Content-Type: application/json
Accept: application/json
```

#### Standard Response Headers (all `/api/*` responses)
```http
Content-Type: application/json; charset=utf-8
Access-Control-Allow-Origin: *
Access-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS
Access-Control-Allow-Headers: Origin, Content-Type, Accept
```

#### CORS Preflight (`OPTIONS /*`)
- **Status:** `204 No Content`
- **Headers:**
```http
Access-Control-Allow-Origin: *
Access-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS
Access-Control-Allow-Headers: Origin, Content-Type, Accept
```

#### Standard Error Response (`400 Bad Request`)
```json
{
  "error": "Human-readable error description"
}
```

#### Standard `StudioState` Envelope
Most state-mutating endpoints (`GET /api/state`, `POST /api/scan`, `PUT /api/report`, `POST /api/structure/apply`, `POST /api/discover-ai`, `POST /api/polish`, `POST /api/generate`) return this object (or embed extra keys alongside it):

```json
{
  "report": { "...": "CapabilityReport JSON object, or null if no project scanned yet" },
  "outputDir": "/abs/path/to/project/.dev-mcp",
  "artifacts": {
    "outputDir": "/abs/path/to/project/.dev-mcp",
    "serverFile": "/abs/path/to/project/.dev-mcp/bin/server.dart",
    "smokeTestFile": "/abs/path/to/project/.dev-mcp/test/smoke_test.dart",
    "reportFile": "/abs/path/to/project/.dev-mcp/capability-report.json",
    "lockFile": "/abs/path/to/project/.dev-mcp/capability-report.lock.json",
    "clientConfigs": {
      "claude_desktop_config.json": "{ ... }",
      "cursor_mcp.json": "{ ... }",
      "vscode_mcp.json": "{ ... }"
    }
  },
  "clientConfigs": {
    "claude_desktop_config.json": "{ ... }",
    "cursor_mcp.json": "{ ... }",
    "vscode_mcp.json": "{ ... }"
  },
  "metaMcpConfigs": {
    "meta_mcp_cursor_claude.json": "{ ... }",
    "meta_mcp_vscode.json": "{ ... }"
  },
  "agentsGuide": "# AI Agent Guide — ...",
  "bridgeRunning": false,
  "activeServerFile": null,
  "webBuildFound": true
}
```

---

### 1.2 Health & State

#### `GET /api/health`
Checks whether the local backend and MCP `stdio` bridge are running.

- **Request Headers:** `Accept: application/json` (optional)
- **Request Body:** None
- **Response (`200 OK`):**
```json
{
  "status": "ok",
  "bridgeRunning": false
}
```

#### `GET /api/state`
Fetches the full active `StudioState`, including the current `CapabilityReport`, generated client configs, Meta-MCP configs, `AGENTS.md` content, and bridge status.

- **Request Headers:** `Accept: application/json` (optional)
- **Request Body:** None
- **Response (`200 OK`):** [`StudioState`](#standard-studiostate-envelope)

---

### 1.3 Scanning & Report Management

#### `POST /api/scan`
Scans a local folder, clones & shallow-scans a remote Git repository URL, or parses a pasted OpenAPI 3.0 YAML/JSON spec. Resets `_lastArtifacts` to `null`.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body (Option A — local path or Git URL):**
```json
{
  "path": "/abs/path/to/project"
}
```
  Remote Git URL example:
```json
{
  "path": "https://github.com/org/repo"
}
```
- **Request Body (Option B — inline OpenAPI spec):**
```json
{
  "projectName": "notes-openapi",
  "specFormat": "yaml",
  "specContent": "openapi: 3.0.3\ninfo:\n  title: Notes\n  version: 1.0.0\npaths:\n  /notes:\n    get:\n      summary: List notes\n"
}
```
  `specFormat`: `"yaml"` (default) or `"json"`. `projectName` defaults to `"uploaded-spec"`.
- **Response (`200 OK`):** [`StudioState`](#standard-studiostate-envelope)
- **Error (`400 Bad Request`):**
```json
{
  "error": "Provide either a local project \"path\" or \"specContent\"."
}
```

#### `PUT /api/report`
Saves edits made to the active `CapabilityReport` (toggles, renamed tools, edited descriptions, `useGroupedTools`, `baseUrl`, `authHeaderName`, `authEnvVar`, etc.).

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:** Full [`CapabilityReport`](#51-capabilityreport) JSON object.
- **Response (`200 OK`):** Updated [`StudioState`](#standard-studiostate-envelope)

---

### 1.4 Structure Preview & Scaffolding

#### `POST /api/structure/preview`
Dry-runs a stack template and returns which files would be created (`create`) vs preserved (`skip`).

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "path": "/abs/path/to/project",
  "templateId": "flutter-melos-monorepo"
}
```
  If `path` is omitted, falls back to the currently scanned report's `projectPath`.
  Supported `templateId` values: `flutter-melos-monorepo`, `flutter-feature-first`, `flutter-layer-first`, `node-express-modular`, `python-fastapi-modular`, `openapi-starter`, `non-invasive-rules`.
- **Response (`200 OK`):**
```json
{
  "templateId": "flutter-melos-monorepo",
  "projectPath": "/abs/path/to/project",
  "createCount": 7,
  "skipCount": 0,
  "files": [
    {
      "relativePath": "melos.yaml",
      "action": "create",
      "description": "Melos workspace config with analyze, test, format, and bootstrap scripts"
    },
    {
      "relativePath": ".env.example",
      "action": "skip",
      "description": "Safe env key template (never commit secrets)"
    }
  ]
}
```
- **Error (`400 Bad Request`):** Missing `path`/`templateId` or unknown `templateId`.

#### `POST /api/structure/apply`
Applies a structure template to disk (existing files are skipped unless `"overwrite": true`) and immediately re-scans the project.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "path": "/abs/path/to/project",
  "templateId": "non-invasive-rules",
  "overwrite": false
}
```
- **Response (`200 OK`):** [`StudioState`](#standard-studiostate-envelope) merged with `"plan"`:
```json
{
  "report": { "...": "Updated CapabilityReport after re-scan" },
  "outputDir": "/abs/path/to/project/.dev-mcp",
  "artifacts": null,
  "clientConfigs": { "...": "..." },
  "metaMcpConfigs": { "...": "..." },
  "agentsGuide": "...",
  "bridgeRunning": false,
  "activeServerFile": null,
  "webBuildFound": true,
  "plan": {
    "templateId": "non-invasive-rules",
    "projectPath": "/abs/path/to/project",
    "createCount": 2,
    "skipCount": 0,
    "files": []
  }
}
```

---

### 1.5 AI Discovery & Description Polishing

#### `POST /api/discover-ai`
Builds a secret-safe snapshot (file tree + non-secret manifests/entrypoints; skips `.env`, `.env.local*`, `.env.prod*`, `.pem`, `.key`, `.p12`, `.pfx`, `.jks`, `.keystore`, `.tfvars`, `id_rsa*`, `*secret*`, `*credential*`), sends it to Google Gemini, classifies proposed operations via `SafetyClassifier`, and merges them into the active report.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "path": "/abs/path/to/project",
  "geminiApiKey": "AIza...",
  "model": "gemini-2.5-flash"
}
```
  - `path` is optional if a project is already scanned.
  - `geminiApiKey` is optional if `GEMINI_API_KEY` is set in the backend process environment.
  - `model` defaults to `"gemini-2.5-flash"`.
- **Response (`200 OK`):** Updated [`StudioState`](#standard-studiostate-envelope) (AI-discovered operations have `"source": "aiDiscovery"` and `"enabled": false` unless auto-classified safe read-only).
- **Error (`400 Bad Request`):** Missing valid directory path or missing Gemini API key.

#### `POST /api/polish`
Uses Gemini to rewrite operation and workflow group descriptions into concise, action-oriented LLM-ready descriptions.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "geminiApiKey": "AIza..."
}
```
- **Response (`200 OK`):** Updated [`StudioState`](#standard-studiostate-envelope)
- **Error (`400 Bad Request`):** No scanned project or empty `geminiApiKey`.

---

### 1.6 Generation, Drift Check, Smoke Test & Audit

#### `POST /api/generate`
Generates the standalone Dart MCP server (`bin/server.dart`), `test/smoke_test.dart`, `capability-report.json`, `capability-report.lock.json`, `configs/*.json`, `Dockerfile`, `README.md`, and `AGENTS.md`.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "report": { "...": "Optional updated CapabilityReport JSON" },
  "outputDir": "/custom/output/dir"
}
```
  Both fields are optional (defaults to the active report and `<projectPath>/.dev-mcp`).
- **Response (`200 OK`):** [`StudioState`](#standard-studiostate-envelope) with populated `artifacts`.

#### `POST /api/check`
Compares a fresh scan of the active project against `capability-report.lock.json`.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "outputDir": "/abs/path/to/project/.dev-mcp"
}
```
  `outputDir` is optional.
- **Response (`200 OK`, no lockfile yet):**
```json
{
  "hasLock": false,
  "message": "No capability-report.lock.json found yet. Generate the server first."
}
```
- **Response (`200 OK`, lockfile present):**
```json
{
  "hasLock": true,
  "drift": {
    "hasDrift": true,
    "addedCount": 1,
    "removedCount": 0,
    "modifiedCount": 0,
    "added": [
      { "id": "...", "method": "GET", "path": "/v2/notes", "...": "..." }
    ],
    "removed": [],
    "modified": []
  }
}
```

#### `POST /api/smoke-test`
Executes `dart run <outputDir>/test/smoke_test.dart` in `<outputDir>`.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "outputDir": "/abs/path/to/project/.dev-mcp"
}
```
  `outputDir` is optional.
- **Response (`200 OK`):**
```json
{
  "exitCode": 0,
  "passed": true,
  "stdout": "Smoke test listed 2 tools: [get_notes, get_note_by_id]\n  PASS GET /notes (get_notes)\nAll 2 enabled tool smoke checks passed!\n",
  "stderr": ""
}
```

#### `POST /api/audit`
Runs `McpAuditRunner` against the generated server, an external HTTP MCP endpoint, or any `stdio` MCP command.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body (Option A — generated server):**
```json
{
  "outputDir": "/abs/path/to/project/.dev-mcp"
}
```
- **Request Body (Option B — HTTP MCP server):**
```json
{
  "url": "http://127.0.0.1:3333/mcp"
}
```
- **Request Body (Option C — external stdio MCP command):**
```json
{
  "command": "node",
  "args": ["path/to/mcp-server.js"]
}
```
- **Response (`200 OK`):** [`McpAuditReport`](#53-mcpauditreport)
```json
{
  "serverName": "notes-api-mcp",
  "protocolVersion": "2024-11-05",
  "toolCount": 2,
  "resourceCount": 4,
  "promptCount": 2,
  "estimatedTokens": 215,
  "score": 100,
  "passed": true,
  "findings": [],
  "toolBreakdown": [
    {
      "name": "get_notes",
      "inferredSafety": "readOnly",
      "hasAnnotations": true,
      "readOnlyHint": true,
      "destructiveHint": false,
      "hasConfirmGuard": false
    }
  ]
}
```

---

### 1.7 Live MCP Bridge & Chat

#### `POST /api/mcp/start`
Spawns the generated `bin/server.dart` over `stdio`, performs the MCP `initialize` handshake, and returns the discovered `tools/list`.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "outputDir": "/abs/path/to/project/.dev-mcp",
  "baseUrl": "http://localhost:3000"
}
```
  Both fields are optional (defaults to `<project>/.dev-mcp` and `report.baseUrl`).
- **Response (`200 OK`):**
```json
{
  "bridgeRunning": true,
  "serverFile": "/abs/path/to/project/.dev-mcp/bin/server.dart",
  "initialize": {
    "jsonrpc": "2.0",
    "id": 1,
    "result": {
      "protocolVersion": "2024-11-05",
      "capabilities": {
        "tools": { "listChanged": false },
        "resources": { "subscribe": false, "listChanged": false },
        "prompts": { "listChanged": false }
      },
      "serverInfo": { "name": "notes-api-mcp", "version": "0.1.0" }
    }
  },
  "tools": [
    {
      "name": "get_notes",
      "description": "[Read-only] List all notes (GET /notes)",
      "annotations": {
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": true,
        "openWorldHint": true
      },
      "inputSchema": { "type": "object", "properties": {} }
    }
  ]
}
```

#### `POST /api/mcp/stop`
Terminates the active `stdio` MCP bridge process.

- **Request Headers:** None required
- **Request Body:** None
- **Response (`200 OK`):**
```json
{
  "bridgeRunning": false
}
```

#### `GET /api/mcp/tools`
Returns the live `tools/list` output from the running MCP bridge.

- **Request Headers:** `Accept: application/json` (optional)
- **Response (`200 OK`):**
```json
{
  "tools": [
    {
      "name": "get_notes",
      "description": "[Read-only] List all notes (GET /notes)",
      "annotations": { "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": true },
      "inputSchema": { "type": "object", "properties": {} }
    }
  ]
}
```
- **Error (`400 Bad Request`):** `{"error": "MCP bridge is not running"}`

#### `POST /api/mcp/call`
Invokes a tool on the active MCP bridge and returns both the JSON-RPC request envelope and response.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "name": "get_notes",
  "arguments": {
    "limit": 10
  }
}
```
- **Response (`200 OK`):**
```json
{
  "request": {
    "jsonrpc": "2.0",
    "method": "tools/call",
    "params": {
      "name": "get_notes",
      "arguments": { "limit": 10 }
    }
  },
  "response": {
    "jsonrpc": "2.0",
    "id": 3,
    "result": {
      "isError": false,
      "content": [
        {
          "type": "text",
          "text": "{\"status\":200,\"method\":\"GET\",\"url\":\"http://localhost:3000/notes?limit=10\",\"body\":[]}"
        }
      ]
    }
  }
}
```

#### `POST /api/chat`
Runs a chat turn against the live MCP bridge.
- If `geminiApiKey` is provided: uses Gemini function calling (up to 6 turns).
- If `geminiApiKey` is omitted/empty: uses offline deterministic keyword matching or explicit `/call <toolName> <jsonArgs>` commands.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:**
```json
{
  "message": "List all notes",
  "history": [
    { "role": "user", "text": "Hello" },
    { "role": "assistant", "text": "Ready to test tools." }
  ],
  "geminiApiKey": "AIza...",
  "model": "gemini-2.5-flash"
}
```
  - `history`, `geminiApiKey`, and `model` are optional.
- **Response (`200 OK`):**
```json
{
  "mode": "gemini",
  "reply": "Here are the notes from the API: ...",
  "toolTraces": [
    {
      "tool": "get_notes",
      "arguments": {},
      "result": {
        "jsonrpc": "2.0",
        "id": 4,
        "result": {
          "isError": false,
          "content": [{ "type": "text", "text": "{...}" }]
        }
      }
    }
  ]
}
```
  `mode` is `"gemini"` or `"offline"`.

---

### 1.8 Static Web UI & Fallback

Any request that does not match an `/api/*` route is served from `apps/dev_mcp_web/build/web` (or the directory passed via `--web-dir` / `DEV_MCP_WEB_DIR`). Unknown paths fall back to `index.html` (`Content-Type: text/html; charset=utf-8`) for SPA routing. If the Flutter Web bundle has not been built, a lightweight HTML status page is returned with `200 OK`.

---

## 2. Generated MCP Server API (`bin/server.dart`)

Every generated server in `<project>/.dev-mcp/bin/server.dart` is a zero-dependency Dart program implementing **MCP protocol version `2024-11-05`**.

### 2.1 Transports, Headers & Preflight

- **`stdio` transport (default):** Line-delimited JSON-RPC 2.0 on `stdin` / `stdout`. Preflight warnings (missing env vars or CLI executables on `PATH`) are logged to `stderr`.
- **HTTP transport (`--http [--port 3333]`):** Binds to `http://127.0.0.1:<port>`.
  - **Response Headers (all responses):**
    ```http
    Access-Control-Allow-Origin: *
    Access-Control-Allow-Headers: Content-Type
    ```
  - **JSON Response Header:**
    ```http
    Content-Type: application/json; charset=utf-8
    ```
  - **CORS Preflight (`OPTIONS *`):** `204 No Content`.

---

### 2.2 HTTP Endpoints (`--http`)

#### `GET /health`
Returns server status and live startup preflight diagnostics.

- **Response (`200 OK`):**
```json
{
  "status": "ok",
  "server": "notes-api-mcp",
  "missingEnvVars": ["NOTES_API_KEY"],
  "missingExecutables": []
}
```

#### `POST /mcp`
Accepts a single JSON-RPC 2.0 request payload and returns the JSON-RPC 2.0 response object.

- **Request Headers:**
```http
Content-Type: application/json
```
- **Request Body:** Any MCP JSON-RPC 2.0 request from [Section 2.3](#23-mcp-json-rpc-20-methods).
- **Response (`200 OK`):** Corresponding JSON-RPC 2.0 response (or `{"ok": true}` for notifications that return `null`).

Any other HTTP path/method returns `404 Not Found`.

---

### 2.3 MCP JSON-RPC 2.0 Methods

#### `initialize`
- **Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "initialize",
  "params": {
    "protocolVersion": "2024-11-05",
    "clientInfo": { "name": "claude-desktop", "version": "1.0.0" }
  }
}
```
- **Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "result": {
    "protocolVersion": "2024-11-05",
    "capabilities": {
      "tools": { "listChanged": false },
      "resources": { "subscribe": false, "listChanged": false },
      "prompts": { "listChanged": false }
    },
    "serverInfo": {
      "name": "notes-api-mcp",
      "version": "0.1.0"
    }
  }
}
```

#### `notifications/initialized`
- **Request:** `{"jsonrpc": "2.0", "method": "notifications/initialized"}`
- **Response:** None (`null` on stdio; `{"ok": true}` on HTTP `POST /mcp`).

#### `ping`
- **Request:** `{"jsonrpc": "2.0", "id": 2, "method": "ping"}`
- **Response:** `{"jsonrpc": "2.0", "id": 2, "result": {}}`

#### `tools/list`
Returns all **enabled** tools (or grouped workflow tools when `useGroupedTools: true`). Every tool includes MCP safety `annotations`.

- **Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/list"
}
```
- **Response (raw endpoint mode):**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "result": {
    "tools": [
      {
        "name": "delete_notes_by_id",
        "description": "[Destructive] Delete a note (DELETE /notes/:id)",
        "annotations": {
          "readOnlyHint": false,
          "destructiveHint": true,
          "idempotentHint": false,
          "openWorldHint": true
        },
        "inputSchema": {
          "type": "object",
          "properties": {
            "id": { "type": "string", "description": "Path parameter id" },
            "confirm": { "type": "boolean", "description": "Required safety confirmation for destructive action." }
          },
          "required": ["id", "confirm"]
        }
      }
    ]
  }
}
```
- **Response (grouped workflow mode):**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "result": {
    "tools": [
      {
        "name": "manage_notes",
        "description": "Workflow tool for notes (4 operations: GET /notes, POST /notes, GET /notes/:id, DELETE /notes/:id).",
        "annotations": {
          "readOnlyHint": false,
          "destructiveHint": true,
          "idempotentHint": false,
          "openWorldHint": true
        },
        "inputSchema": {
          "type": "object",
          "properties": {
            "action": {
              "type": "string",
              "enum": ["get_notes", "post_notes", "get_notes_by_id", "delete_notes_by_id"],
              "description": "Operation to perform within manage_notes."
            },
            "id": { "type": "string" },
            "confirm": { "type": "boolean", "description": "Must be true for destructive actions." }
          },
          "required": ["action"]
        }
      }
    ]
  }
}
```

#### `tools/call`
- **Request (raw endpoint mode):**
```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "get_notes_by_id",
    "arguments": { "id": "42" }
  }
}
```
- **Request (grouped workflow mode):**
```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "manage_notes",
    "arguments": {
      "action": "delete_notes_by_id",
      "id": "42",
      "confirm": true
    }
  }
}
```
- **Response (destructive guard blocked):**
```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "result": {
    "isError": true,
    "content": [
      {
        "type": "text",
        "text": "Confirmation required: \"delete_notes_by_id\" is flagged as destructive. Pass {\"confirm\": true} to execute."
      }
    ]
  }
}
```

#### `resources/list`
Lists the 4 built-in secret-safe MCP resources.

- **Request:** `{"jsonrpc": "2.0", "id": 5, "method": "resources/list"}`
- **Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 5,
  "result": {
    "resources": [
      {
        "uri": "project://profile",
        "name": "Project Profile & Stack Readiness",
        "description": "Detected tech stacks, architecture hints, packages, and configuration status.",
        "mimeType": "application/json"
      },
      {
        "uri": "project://tree",
        "name": "Secret-Safe Repository Map",
        "description": "File tree, language breakdown, entrypoints, and config files (secrets excluded).",
        "mimeType": "application/json"
      },
      {
        "uri": "project://env-keys",
        "name": "Environment Variable Keys",
        "description": "Secret-safe environment variable key names discovered in .env* files (no values).",
        "mimeType": "application/json"
      },
      {
        "uri": "project://docs",
        "name": "Project Documentation Excerpts",
        "description": "README and docs excerpts discovered in the repository.",
        "mimeType": "text/markdown"
      }
    ]
  }
}
```

#### `resources/read`
- **Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 6,
  "method": "resources/read",
  "params": { "uri": "project://profile" }
}
```
- **Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 6,
  "result": {
    "contents": [
      {
        "uri": "project://profile",
        "mimeType": "application/json",
        "text": "{\n  \"projectName\": \"notes-api\",\n  \"baseUrl\": \"http://localhost:3000\",\n  \"detectedStacks\": [\"Node.js\", \"Node/Express\"],\n  \"profile\": { ... }\n}"
      }
    ]
  }
}
```
- **Error (unknown URI):** JSON-RPC error `-32602` (`"Resource not found: <uri>"`).

#### `prompts/list`
- **Request:** `{"jsonrpc": "2.0", "id": 7, "method": "prompts/list"}`
- **Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 7,
  "result": {
    "prompts": [
      {
        "name": "explore_project",
        "description": "Orient an AI agent on notes-api (Node.js, Node/Express) using MCP resources and safe tools.",
        "arguments": []
      },
      {
        "name": "extend_mcp_rules",
        "description": "Guide an AI coding agent to add custom routes/scripts via .dev-mcp/rules.yaml.",
        "arguments": []
      }
    ]
  }
}
```

#### `prompts/get`
- **Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 8,
  "method": "prompts/get",
  "params": { "name": "explore_project" }
}
```
- **Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 8,
  "result": {
    "description": "Orient an AI agent on notes-api ...",
    "messages": [
      {
        "role": "user",
        "content": {
          "type": "text",
          "text": "You are connected to the MCP server for \"notes-api\"..."
        }
      }
    ]
  }
}
```
- **Error (unknown prompt):** JSON-RPC error `-32602` (`"Prompt not found: <name>"`).

---

### 2.4 Tool Execution Response Shapes

Inside `result.content[0].text` (JSON-encoded string), each execution engine returns:

#### `HTTP` route
```json
{
  "status": 200,
  "method": "GET",
  "url": "http://localhost:3000/notes",
  "body": []
}
```
(`isError` is `true` when HTTP status `>= 400` or request fails.)

#### `CLI` command (live)
```json
{
  "exitCode": 0,
  "stdout": "...",
  "stderr": ""
}
```
#### `CLI` command (`{"dryRun": true}`)
```json
{
  "dryRun": true,
  "executable": "npm",
  "args": ["run", "test"],
  "workingDirectory": "/abs/path/to/project"
}
```

#### `QUERY` (DB schema with `SQLITE_DB_PATH` + `sqlite3` CLI)
```json
{
  "executed": true,
  "engine": "sqlite3",
  "table": "notes",
  "sql": "SELECT * FROM \"notes\" WHERE \"id\" = ? LIMIT 25;",
  "rows": [{ "id": 1, "title": "Hello" }]
}
```
#### `QUERY` (without `SQLITE_DB_PATH`, safe preview mode)
```json
{
  "executed": false,
  "table": "notes",
  "sql": "SELECT * FROM \"notes\" LIMIT 25;",
  "boundParams": [],
  "columns": [{ "name": "id", "type": "integer" }],
  "note": "Set SQLITE_DB_PATH (with sqlite3 CLI) to execute live read-only rows."
}
```

#### `INSPECT` (read-only metadata)
Returns the embedded `inspectPayload` JSON directly (e.g., packages list, route list, GraphQL operations, gRPC services, Docker Compose services, or repo overview).

---

### 2.5 JSON-RPC Error Codes

| Code | Meaning |
| :--- | :--- |
| `-32700` | Parse error (invalid JSON line received on `stdin`) |
| `-32601` | Method not found |
| `-32602` | Resource or prompt not found (`resources/read`, `prompts/get`) |

---

## 3. Meta-MCP Control-Plane API (`dev-mcp mcp`)

Running `dev-mcp mcp [default-project-path]` exposes `dev-mcp-server` **itself** as an MCP server over `stdio` (`serverInfo.name = "dev-mcp-control-plane"`, `version = "0.1.0"`, `protocolVersion = "2024-11-05"`), enabling AI coding agents (Claude Code, Cursor, VS Code, Antigravity) to inspect repositories, register custom `.dev-mcp/rules.yaml` tools, generate servers, check drift, run smoke tests, and audit servers autonomously.

### 3.1 Transport & Core Methods

- **Transport:** Line-delimited JSON-RPC 2.0 on `stdin` / `stdout`.
- **Methods:** `initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`.
- **Errors:** `-32700` (Parse error), `-32601` (Method not found).
- **Capabilities:** `{"tools": {"listChanged": false}}`.

### 3.2 Control-Plane Tools

Every tool returns standard MCP `result`:
```json
{
  "isError": false,
  "content": [{ "type": "text", "text": "<pretty-printed JSON payload>" }]
}
```

#### 1. `scan_project`
- **Annotations:** `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments:**
```json
{ "path": "/abs/path/to/repo" }
```
  (`path` optional — defaults to the workspace passed to `dev-mcp mcp`.)
- **Result payload (parsed JSON inside `content[0].text`):**
```json
{
  "report": { "...": "CapabilityReport JSON" },
  "overview": {
    "files": ["README.md", "src/main.rs"],
    "extensions": { ".md": 1, ".rs": 1 },
    "entrypoints": ["src/main.rs"],
    "configFiles": ["Cargo.toml"],
    "docs": [{ "path": "README.md", "excerpt": "..." }]
  },
  "unstandardizedFallbackActive": false
}
```

#### 2. `scaffold_structure`
- **Annotations:** `readOnlyHint: false`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments:**
```json
{
  "path": "/abs/path/to/repo",
  "templateId": "non-invasive-rules",
  "dryRun": true
}
```
  (`templateId` required.)
- **Result payload:** `StructurePlan` JSON when `dryRun: true`, or `{"plan": ..., "report": ...}` when applied.

#### 3. `register_custom_rule`
- **Annotations:** `readOnlyHint: false`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments (HTTP example):**
```json
{
  "path": "/abs/path/to/repo",
  "kind": "http",
  "toolName": "get_orders",
  "summary": "List orders",
  "description": "Fetches paginated orders from the internal service",
  "safety": "readOnly",
  "method": "GET",
  "routePath": "/api/orders",
  "parameters": [
    { "name": "limit", "location": "query", "type": "integer", "required": false, "description": "Max items" }
  ],
  "regenerate": true
}
```
- **Arguments (CLI example):**
```json
{
  "path": "/abs/path/to/repo",
  "kind": "cli",
  "toolName": "run_sync",
  "summary": "Run sync script",
  "safety": "write",
  "executable": "python3",
  "args": ["scripts/sync.py"],
  "workingDirectory": ".",
  "regenerate": false
}
```
  Required: `kind` (`"http"` | `"cli"`), `toolName`. When `kind: "cli"`, `executable` is also required.
- **Result payload:**
```json
{
  "rulesFile": "/abs/path/to/repo/.dev-mcp/rules.yaml",
  "registeredOperation": { "...": "SafetyClassifier-processed CapabilityOperation" },
  "totalOperations": 5,
  "artifacts": { "...": "Present when regenerate=true" }
}
```

#### 4. `generate_mcp_server`
- **Annotations:** `readOnlyHint: false`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments:**
```json
{
  "path": "/abs/path/to/repo",
  "includeWrite": false,
  "grouped": false,
  "outputDir": "/custom/out"
}
```
- **Result payload:**
```json
{
  "artifacts": { "...": "GeneratedArtifacts JSON" },
  "agentsGuide": "/abs/path/to/repo/.dev-mcp/AGENTS.md",
  "summary": "5 operations: 3 read-only, 1 write, 1 destructive (3 enabled)"
}
```

#### 5. `check_mcp_drift`
- **Annotations:** `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments:**
```json
{
  "path": "/abs/path/to/repo",
  "mcpDir": "/abs/path/to/repo/.dev-mcp"
}
```
- **Result payload:** [`DriftReport`](#52-driftreport) JSON.

#### 6. `run_mcp_smoke_test`
- **Annotations:** `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`
- **Arguments:**
```json
{
  "path": "/abs/path/to/repo",
  "mcpDir": "/abs/path/to/repo/.dev-mcp"
}
```
- **Result payload:**
```json
{
  "passed": true,
  "exitCode": 0,
  "stdout": "...",
  "stderr": ""
}
```

#### 7. `audit_mcp_server`
- **Annotations:** `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: true`
- **Arguments:**
```json
{
  "path": "/abs/path/to/repo",
  "url": "http://127.0.0.1:3333/mcp",
  "command": "node",
  "args": ["server.js"]
}
```
  All fields optional: omit `url` and `command` to audit `<path>/.dev-mcp/bin/server.dart`.
- **Result payload:** [`McpAuditReport`](#53-mcpauditreport) JSON.

---

## 4. Outbound External APIs

### 4.1 Google Gemini API (`generateContent`)

Only invoked when the user explicitly opts in via `--ai-discover`, `--auto-ai` (with `GEMINI_API_KEY`), **AI Discover**, **Polish with AI**, or Chat with a Gemini API key.

- **Endpoint:**
```http
POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={geminiApiKey}
```
  Default `{model}`: `gemini-2.5-flash`
- **Request Headers:**
```http
Content-Type: application/json
```
- **Authentication:** Query parameter `key={geminiApiKey}` (BYO key; never persisted to disk).

#### A. AI Capability Discovery (`AiDiscoveryService.discover`)
- **Request Body:**
```json
{
  "contents": [
    {
      "role": "user",
      "parts": [
        {
          "text": "You are an expert MCP server architect. Analyze this secret-safe project snapshot and propose candidate MCP tool capabilities.\n... Snapshot: {\"projectName\":\"...\",\"fileTree\":[...],\"fileSnippets\":{...}}"
        }
      ]
    }
  ],
  "generationConfig": {
    "temperature": 0.1,
    "responseMimeType": "application/json"
  }
}
```
- **Expected Model JSON Payload (inside `candidates[0].content.parts[0].text`):**
```json
{
  "detectedStacks": ["Custom/Internal"],
  "architectureHints": ["cli-scripts"],
  "operations": [
    {
      "toolName": "check_status",
      "kind": "http",
      "method": "GET",
      "path": "/status",
      "executable": "",
      "args": [],
      "summary": "Check service status",
      "description": "Returns service health and uptime.",
      "sourceFile": "src/routes.ext",
      "parameters": [
        { "name": "verbose", "location": "query", "type": "boolean", "required": false, "description": "Include subsystem details" }
      ]
    }
  ]
}
```

#### B. Description Polishing (`ChatAgent.polishDescriptions`)
- **Request Body:**
```json
{
  "generationConfig": { "responseMimeType": "application/json" },
  "contents": [
    {
      "role": "user",
      "parts": [
        {
          "text": "Rewrite concise, clear, action-oriented MCP tool descriptions for an AI agent. Return JSON with keys \"operations\" (map of id -> description) and \"groups\" (map of id -> description).\n\n{\"projectName\":\"...\",\"operations\":[...],\"groups\":[...]}"
        }
      ]
    }
  ]
}
```
- **Expected Model JSON Payload:**
```json
{
  "operations": { "op_id": "Clear LLM-ready description." },
  "groups": { "group_notes": "Create, read, update, and delete notes." }
}
```

#### C. Multi-Turn Chat with Function Calling (`ChatAgent._replyWithGemini`)
- **Request Body:**
```json
{
  "contents": [
    { "role": "user", "parts": [{ "text": "List all notes" }] }
  ],
  "tools": [
    {
      "functionDeclarations": [
        {
          "name": "get_notes",
          "description": "[Read-only] List all notes (GET /notes)",
          "parameters": { "type": "object", "properties": {} }
        }
      ]
    }
  ]
}
```
- When Gemini returns `candidates[0].content.parts[].functionCall`, `ChatAgent` executes the tool via `McpBridge.callTool()` and sends back:
```json
{
  "role": "user",
  "parts": [
    {
      "functionResponse": {
        "name": "get_notes",
        "response": {
          "result": {
            "isError": false,
            "content": [{ "type": "text", "text": "..." }]
          }
        }
      }
    }
  ]
}
```
  (Loops up to `6` turns until Gemini returns a plain text answer.)

---

### 4.2 Target Project Upstream HTTP API

When a generated MCP server executes an `HTTP` tool (`_executeHttpRoute`), it sends an HTTP request to `BASE_URL` (from `Platform.environment['BASE_URL']` or scanned default):

- **URL:** `{BASE_URL}{resolvedPath}?{queryParams}` (`:param` and `{param}` segments are URL-encoded via `Uri.encodeComponent`).
- **Headers:**
```http
Accept: application/json
Content-Type: application/json            # Only on POST / PUT / PATCH with non-empty body
<extraHeaders from header params>         # Optional, per ParameterLocation.header
<authHeaderName>: <env[authEnvVar]>       # Optional, read from runtime env only
```
- **Body:** JSON object composed of all `ParameterLocation.body` parameters (only sent on `POST`, `PUT`, `PATCH`).

---

## 5. Shared Data Models Reference

### 5.1 `CapabilityReport`
```json
{
  "schemaVersion": "1.0",
  "projectName": "notes-api",
  "projectPath": "/abs/path/to/notes-api",
  "detectedStacks": ["Node.js", "Node/Express", "DB Schema"],
  "baseUrl": "http://localhost:3000",
  "scannedAt": "2026-12-26T04:29:02.000Z",
  "useGroupedTools": false,
  "authHeaderName": "Authorization",
  "authEnvVar": "NOTES_API_KEY",
  "summary": {
    "total": 6,
    "readOnly": 3,
    "write": 2,
    "destructive": 1,
    "enabled": 3
  },
  "operations": [
    {
      "id": "express_get_get_notes",
      "toolName": "get_notes",
      "method": "GET",
      "path": "/notes",
      "summary": "List all notes",
      "description": "List all notes",
      "safety": "readOnly",
      "enabled": true,
      "requiresConfirmation": false,
      "source": "express",
      "parameters": [
        { "name": "q", "location": "query", "type": "string", "required": false, "description": "" }
      ],
      "riskReasons": [],
      "authHints": [],
      "groupId": "group_notes",
      "sourceFile": "server.js",
      "sourceLine": 12,
      "fingerprint": "...",
      "metadata": {}
    }
  ],
  "groups": [
    {
      "id": "group_notes",
      "name": "manage_notes",
      "description": "Workflow tool for notes (...).",
      "operationIds": ["express_get_get_notes"],
      "enabled": true
    }
  ],
  "envRequirements": [
    { "name": "NOTES_API_KEY", "sourceFile": ".env.example", "isSecretLike": true }
  ],
  "profile": {
    "detectedStacks": ["Node.js", "Node/Express"],
    "architectureHints": [],
    "packages": [{ "name": "notes-api", "relativePath": ".", "stack": "Node/Express", "dependencies": ["express"] }],
    "configRequirements": [
      { "id": "toolchain_node", "name": "Node.js & npm", "category": "toolchain", "required": true, "satisfied": true, "details": "...", "sourceFile": "package.json" }
    ],
    "suggestions": [
      { "id": "openapi-starter", "title": "...", "stack": "OpenAPI", "description": "...", "unlocksSummary": "...", "isNonInvasive": true, "recommended": false, "previewPaths": ["openapi.yaml", ".env.example"] }
    ],
    "readinessNotes": []
  }
}
```

Enums:
- `safety`: `"readOnly"` | `"write"` | `"destructive"`
- `source`: `"openApi"` | `"express"` | `"fastApi"` | `"cli"` | `"dbSchema"` | `"workspace"` | `"frameworkRoute"` | `"rules"` | `"aiDiscovery"` | `"manual"`
- `parameters[].location`: `"path"` | `"query"` | `"body"` | `"header"`

### 5.2 `DriftReport`
```json
{
  "hasDrift": true,
  "addedCount": 1,
  "removedCount": 0,
  "modifiedCount": 1,
  "added": [{ "...": "CapabilityOperation" }],
  "removed": [{ "...": "CapabilityOperation" }],
  "modified": [
    {
      "id": "express_post_post_notes",
      "method": "POST",
      "path": "/notes",
      "reasons": ["Parameter count changed (2 -> 3)"]
    }
  ]
}
```

### 5.3 `McpAuditReport`
```json
{
  "serverName": "notes-api-mcp",
  "protocolVersion": "2024-11-05",
  "toolCount": 2,
  "resourceCount": 4,
  "promptCount": 2,
  "estimatedTokens": 240,
  "score": 90,
  "passed": true,
  "findings": [
    {
      "severity": "medium",
      "code": "missing_mcp_annotations",
      "message": "Tool \"foo\" is missing MCP annotations (readOnlyHint / destructiveHint).",
      "toolName": "foo",
      "recommendation": "Emit `annotations: {readOnlyHint, destructiveHint}`..."
    }
  ],
  "toolBreakdown": [
    {
      "name": "foo",
      "inferredSafety": "write",
      "hasAnnotations": false,
      "readOnlyHint": null,
      "destructiveHint": null,
      "hasConfirmGuard": false
    }
  ]
}
```

Scoring deductions: `high` = `-25`, `medium` = `-10`, `low` = `-3`, `info` = `0` (clamped to `0..100`). `passed` is `true` when there are no `high` severity findings.

Known audit finding codes:
- `no_tools_exposed` (`medium`)
- `context_token_bloat` (`medium` — `> 25` tools or `> 6000` estimated tokens)
- `no_mcp_resources` (`info`)
- `prompt_injection_pattern` (`high`)
- `unguarded_execution_tool` (`high`)
- `unguarded_destructive_tool` (`high`)
- `missing_mcp_annotations` (`medium`)
- `mismatched_destructive_hint` (`high`)
- `weak_tool_description` (`low`)
- `secret_in_tool_arguments` (`medium`)
