# Security Policy

## Core Security Guarantees in dev-mcp-server

1. **Secret-Safe Environment Scanning:** `EnvScanner` reads `.env*` variable **names only** (such as `NOTES_API_KEY`) to tell developers which environment variables a generated MCP server needs. It never reads, logs, stores, or transmits `.env` values.
2. **Secret-Safe AI Discovery (`--ai-discover`):** `AiDiscoveryService` explicitly excludes `.env`, `.env.local*`, `.env.prod*`, `.pem`, `.key`, `.p12`, `*secret*`, and `*credential*` files when building project snapshots. All AI-proposed tools still pass through `SafetyClassifier` and require human review before generation.
3. **Safe by Default:** Generated MCP servers only auto-enable non-admin `readOnly` operations. `write` and `destructive` operations (`DELETE`, `/admin/*`, purge/reset scripts) are disabled by default.
4. **Destructive Confirmation Guards:** Operations flagged as `destructive` require an explicit `{"confirm": true}` argument at runtime before executing.
5. **Non-Destructive Structure Scaffolding (`dev-mcp init`):** `StructureScaffolder` skips existing files by default so user code and local `.env` files are never silently overwritten.
6. **Read-Only SQLite Query Guards:** Generated `QUERY` tools validate filter column names against the scanned schema whitelist, reject invalid SQL identifiers, escape literal values, and invoke `sqlite3` with `-readonly`.

## Reporting a Vulnerability

If you discover a security issue (such as secret leakage, command injection in generated CLI tools, or unsafe defaults), please do **not** open a public issue with exploit details.

Instead:
- Report it privately via **GitHub Security Advisories** on the repository, or contact the maintainers directly with reproduction steps and impact assessment.
- We will acknowledge reports promptly and release fixes before public disclosure.
