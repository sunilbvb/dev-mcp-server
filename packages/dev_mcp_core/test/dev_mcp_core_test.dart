import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dev_mcp_core_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('EnvScanner reads keys only and never stores secret values', () {
    File(p.join(tempDir.path, '.env')).writeAsStringSync('''
PORT=4000
API_SECRET_KEY=super_secret_do_not_leak
NOTES_TOKEN=tok_12345
''');

    final envs = EnvScanner().scan(tempDir);
    expect(envs.map((e) => e.name), containsAll(['PORT', 'API_SECRET_KEY', 'NOTES_TOKEN']));
    expect(envs.firstWhere((e) => e.name == 'API_SECRET_KEY').isSecretLike, isTrue);
    expect(envs.firstWhere((e) => e.name == 'PORT').isSecretLike, isFalse);

    final serialized = jsonEncode(envs.map((e) => e.toJson()).toList());
    expect(serialized, isNot(contains('super_secret_do_not_leak')));
    expect(serialized, isNot(contains('tok_12345')));
  });

  test('ExpressScanner extracts mounted router routes, params, and safe defaults', () {
    File(p.join(tempDir.path, 'package.json')).writeAsStringSync('{"name":"notes-api"}');
    File(p.join(tempDir.path, 'app.js')).writeAsStringSync('''
const express = require('express');
const notesRouter = require('./routes/notes');
const app = express();
app.use('/api/notes', notesRouter);
app.listen(4500);
''');
    Directory(p.join(tempDir.path, 'routes')).createSync();
    File(p.join(tempDir.path, 'routes', 'notes.js')).writeAsStringSync('''
const express = require('express');
const router = express.Router();

// List all notes with optional search query
router.get('/', (req, res) => {
  const { q } = req.query;
  res.json([]);
});

// Create a new note
router.post('/', requireAuth, (req, res) => {
  const { title, body } = req.body;
  res.status(201).json({ title, body });
});

// Delete note permanently
router.delete('/:id', requireAuth, (req, res) => {
  res.status(204).end();
});

module.exports = router;
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.projectName, equals('notes-api'));
    expect(report.baseUrl, equals('http://localhost:4500'));
    expect(report.detectedStacks, contains('Node/Express'));
    expect(report.summary.total, equals(3));
    expect(report.summary.readOnly, equals(1));
    expect(report.summary.write, equals(1));
    expect(report.summary.destructive, equals(1));
    expect(report.summary.enabled, equals(1)); // safe by default

    final getOp = report.operations.firstWhere((o) => o.method == 'GET');
    expect(getOp.path, equals('/api/notes'));
    expect(getOp.enabled, isTrue);
    expect(getOp.parameters.map((e) => e.name), contains('q'));

    final deleteOp = report.operations.firstWhere((o) => o.method == 'DELETE');
    expect(deleteOp.safety, equals(OperationSafety.destructive));
    expect(deleteOp.enabled, isFalse);
    expect(deleteOp.requiresConfirmation, isTrue);
  });

  test('FastApiScanner extracts Pydantic body fields, Depends auth, and docstrings', () {
    File(p.join(tempDir.path, 'main.py')).writeAsStringSync('''
from fastapi import FastAPI, Depends
from pydantic import BaseModel

app = FastAPI()

class NoteCreate(BaseModel):
    title: str
    content: str
    pinned: bool = False

@app.get("/notes")
async def list_notes(search: str = ""):
    """Search and list saved notes."""
    return []

@app.post("/notes")
async def create_note(note: NoteCreate, user = Depends(get_current_user)):
    """Create a note."""
    return note
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.detectedStacks, contains('Python/FastAPI'));
    expect(report.operations.length, equals(2));

    final createOp = report.operations.firstWhere((o) => o.method == 'POST');
    expect(createOp.authHints, contains('Depends(get_current_user)'));
    expect(createOp.parameters.map((p) => p.name), containsAll(['title', 'content', 'pinned']));
  });

  test('OpenApiScanner parses YAML spec with \$ref resolution', () {
    File(p.join(tempDir.path, 'openapi.yaml')).writeAsStringSync('''
openapi: 3.0.3
info:
  title: Notes API
  version: 1.0.0
servers:
  - url: http://localhost:8080
paths:
  /notes:
    get:
      summary: List notes
      parameters:
        - name: tag
          in: query
          schema:
            type: string
    post:
      summary: Create note
      requestBody:
        content:
          application/json:
            schema:
              \$ref: '#/components/schemas/NoteInput'
components:
  schemas:
    NoteInput:
      type: object
      required: [title]
      properties:
        title:
          type: string
        body:
          type: string
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.detectedStacks, contains('OpenAPI'));
    expect(report.baseUrl, equals('http://localhost:8080'));
    expect(report.operations.length, equals(2));
  });

  test('DriftDetector flags added, removed, and modified operations', () {
    final baseOp = CapabilityOperation(
      id: 'get_notes',
      toolName: 'list_notes',
      method: 'GET',
      path: '/notes',
      summary: 'List notes',
      description: 'List notes',
      safety: OperationSafety.readOnly,
      enabled: true,
      requiresConfirmation: false,
      source: OperationSource.express,
      fingerprint: 'aaa111',
    );

    final locked = CapabilityReport(
      schemaVersion: '1.0',
      projectName: 'notes',
      projectPath: tempDir.path,
      detectedStacks: const ['Node/Express'],
      baseUrl: 'http://localhost:3000',
      scannedAt: DateTime.now().toUtc(),
      operations: [baseOp],
      groups: const [],
      envRequirements: const [],
    );

    final current = locked.copyWith(
      operations: [
        baseOp.copyWith(fingerprint: 'bbb222'),
        baseOp.copyWith(
          id: 'post_notes',
          toolName: 'create_notes',
          method: 'POST',
          fingerprint: 'ccc333',
        ),
      ],
    );

    final drift = DriftDetector().compare(locked: locked, current: current);
    expect(drift.hasDrift, isTrue);
    expect(drift.added.length, equals(1));
    expect(drift.modified.length, equals(1));
    expect(drift.removed, isEmpty);
  });

  test('McpServerGenerator writes runnable MCP server and smoke test passes', () async {
    File(p.join(tempDir.path, 'app.js')).writeAsStringSync('''
const express = require('express');
const app = express();
app.get('/notes', (req, res) => res.json([]));
app.delete('/notes/:id', (req, res) => res.status(204).end());
''');

    final report = ProjectScanner().scan(tempDir.path);
    final artifacts = McpServerGenerator().generate(report);

    expect(File(artifacts.serverFile).existsSync(), isTrue);
    expect(File(artifacts.smokeTestFile).existsSync(), isTrue);

    final smokeResult = await Process.run(
      Platform.resolvedExecutable,
      ['run', artifacts.smokeTestFile],
      workingDirectory: artifacts.outputDir,
    );
    expect(smokeResult.exitCode, equals(0), reason: '${smokeResult.stdout}\n${smokeResult.stderr}');
  });

  test('CliScanner and DbSchemaScanner discover scripts, SQL tables, and Prisma models', () async {
    File(p.join(tempDir.path, 'package.json')).writeAsStringSync(jsonEncode({
      'name': 'cli-db-demo',
      'scripts': {
        'test': 'jest',
        'db:reset': 'rm -rf data',
      },
    }));
    File(p.join(tempDir.path, 'schema.sql')).writeAsStringSync('''
CREATE TABLE notes (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  archived BOOLEAN
);
''');
    File(p.join(tempDir.path, 'schema.prisma')).writeAsStringSync('''
model Tag {
  id Int @id
  name String
}
''');

    var report = ProjectScanner().scan(tempDir.path);
    expect(report.detectedStacks, containsAll(['CLI Scripts', 'DB Schema']));

    final testOp = report.operations.firstWhere((o) => o.toolName == 'run_npm_test');
    expect(testOp.safety, equals(OperationSafety.readOnly));
    expect(testOp.enabled, isTrue);

    final resetOp = report.operations.firstWhere((o) => o.toolName == 'run_npm_db_reset');
    expect(resetOp.safety, equals(OperationSafety.destructive));
    expect(resetOp.enabled, isFalse);

    final sqlOp = report.operations.firstWhere((o) => o.toolName == 'query_notes');
    expect(sqlOp.safety, equals(OperationSafety.readOnly));
    expect(sqlOp.parameters.map((p) => p.name), contains('filter_title'));

    final prismaOp = report.operations.firstWhere((o) => o.toolName == 'query_tag');
    expect(prismaOp.parameters.map((p) => p.name), contains('filter_name'));

    // Enable all tools (including destructive with confirmation guard) and verify full smoke test passes.
    report = report.copyWith(
      operations: report.operations.map((o) => o.copyWith(enabled: true)).toList(),
    );
    final artifacts = McpServerGenerator().generate(report);
    final smokeResult = await Process.run(
      Platform.resolvedExecutable,
      ['run', artifacts.smokeTestFile],
      workingDirectory: artifacts.outputDir,
    );
    expect(smokeResult.exitCode, equals(0), reason: '${smokeResult.stdout}\n${smokeResult.stderr}');
    expect(smokeResult.stdout.toString(), contains('All 4 enabled tool smoke checks passed!'));
  });

  test('StackDetector & DartFlutterMelosScanner handle Flutter + Melos monorepo', () {
    File(p.join(tempDir.path, 'melos.yaml')).writeAsStringSync('''
name: shop_workspace
packages:
  - apps/**
  - packages/**
scripts:
  analyze_all:
    run: melos exec -- dart analyze .
    description: Analyze every package
  build_app:
    run: flutter build apk
    description: Build release APK
''');

    final appDir = Directory(p.join(tempDir.path, 'apps', 'mobile_app'))
      ..createSync(recursive: true);
    File(p.join(appDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: mobile_app
environment:
  sdk: ^3.5.0
dependencies:
  flutter:
    sdk: flutter
  flutter_riverpod: ^2.5.0
  go_router: ^14.0.0
dev_dependencies:
  build_runner: ^2.4.0
''');
    File(p.join(appDir.path, 'l10n.yaml')).writeAsStringSync('arb-dir: lib/l10n\n');
    Directory(p.join(appDir.path, 'lib', 'features', 'cart', 'data'))
        .createSync(recursive: true);
    Directory(p.join(appDir.path, 'lib', 'features', 'cart', 'domain'))
        .createSync(recursive: true);
    Directory(p.join(appDir.path, 'test')).createSync(recursive: true);

    final coreDir = Directory(p.join(tempDir.path, 'packages', 'shared_core'))
      ..createSync(recursive: true);
    File(p.join(coreDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: shared_core
environment:
  sdk: ^3.5.0
''');
    Directory(p.join(coreDir.path, 'test')).createSync(recursive: true);

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.projectName, equals('shop_workspace'));
    expect(report.detectedStacks, containsAll(['Melos Monorepo', 'Flutter', 'Dart']));
    expect(report.profile, isNotNull);
    expect(report.profile!.packages.length, equals(2));
    expect(
      report.profile!.architectureHints,
      containsAll(['melos-monorepo', 'feature-first', 'clean-architecture', 'riverpod', 'go_router']),
    );
    expect(
      report.profile!.configRequirements.map((c) => c.id),
      containsAll(['toolchain_dart', 'toolchain_flutter', 'toolchain_melos', 'config_build_runner', 'config_l10n']),
    );

    final analyzeScript = report.operations.firstWhere((o) => o.toolName == 'melos_analyze_all');
    expect(analyzeScript.safety, equals(OperationSafety.readOnly));
    expect(analyzeScript.enabled, isTrue);

    final buildScript = report.operations.firstWhere((o) => o.toolName == 'melos_build_app');
    expect(buildScript.safety, equals(OperationSafety.write));
    expect(buildScript.enabled, isFalse);

    final pkgTest = report.operations.firstWhere((o) => o.toolName == 'dart_test_shared_core');
    expect(pkgTest.metadata['workingDirectory'], equals(p.join('packages', 'shared_core')));
    expect(pkgTest.enabled, isTrue);
  });

  test('RulesScanner extracts declarative operations and custom pattern rules', () {
    Directory(p.join(tempDir.path, '.dev-mcp')).createSync(recursive: true);
    File(p.join(tempDir.path, '.dev-mcp', 'rules.yaml')).writeAsStringSync('''
operations:
  - kind: cli
    toolName: git_status_check
    summary: Check git status
    safety: readOnly
    executable: git
    args: [status, --short]
rules:
  - kind: http
    pathContains: controllers/
    extensions: [.go]
    pattern: 'Route\\("(?<method>GET|POST)",\\s*"(?<path>[^"]+)"\\)'
''');
    final ctrlDir = Directory(p.join(tempDir.path, 'controllers'))..createSync();
    File(p.join(ctrlDir.path, 'orders.go')).writeAsStringSync('''
package controllers
func init() {
  Route("GET", "/orders")
  Route("POST", "/orders")
}
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.operations.map((o) => o.toolName), containsAll(['git_status_check', 'list_orders', 'create_orders']));
    final getOrders = report.operations.firstWhere((o) => o.toolName == 'list_orders');
    expect(getOrders.safety, equals(OperationSafety.readOnly));
    expect(getOrders.enabled, isTrue);
  });

  test('StructureScaffolder previews, skips existing files, scaffolds, and unlocks MCP tools', () {
    // Unstructured Flutter project with existing pubspec.yaml and no tools yet
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: my_flutter_app
dependencies:
  flutter:
    sdk: flutter
''');
    File(p.join(tempDir.path, 'analysis_options.yaml')).writeAsStringSync('# keep me\n');

    final initial = ProjectScanner().scan(tempDir.path);
    expect(initial.detectedStacks, contains('Flutter'));
    expect(initial.profile!.suggestions.map((s) => s.id), containsAll([
      'flutter-melos-monorepo',
      'flutter-feature-first',
      'non-invasive-rules',
    ]));

    final scaffolder = StructureScaffolder();
    final plan = scaffolder.preview(tempDir.path, 'flutter-melos-monorepo');
    final analysisPlan = plan.files.firstWhere((f) => f.relativePath == 'analysis_options.yaml');
    expect(analysisPlan.action, equals('skip'));
    expect(plan.files.firstWhere((f) => f.relativePath == 'melos.yaml').action, equals('create'));

    final applied = scaffolder.apply(tempDir.path, 'flutter-melos-monorepo');
    // Existing file was not overwritten
    expect(
      File(p.join(tempDir.path, 'analysis_options.yaml')).readAsStringSync(),
      equals('# keep me\n'),
    );
    // Re-scanned report now includes Melos workspace tools
    expect(applied.report.detectedStacks, contains('Melos Monorepo'));
    expect(applied.report.operations.map((o) => o.toolName), contains('melos_analyze'));
  });

  test('Empty project returns readiness notes and structure suggestions instead of failing', () {
    final report = ProjectScanner().scan(tempDir.path);
    expect(report.operations, isEmpty);
    expect(report.profile, isNotNull);
    expect(report.profile!.readinessNotes, isNotEmpty);
    expect(report.profile!.suggestions, isNotEmpty);
  });

  test('MultiStackRouteScanner extracts Next.js, NestJS, Go, Rust, Spring, and Flask routes', () {
    // Next.js App Router + NestJS
    File(p.join(tempDir.path, 'package.json')).writeAsStringSync(jsonEncode({
      'name': 'polyglot-api',
      'dependencies': {'next': '^15.0.0', '@nestjs/core': '^10.0.0'},
    }));
    final nextDir = Directory(p.join(tempDir.path, 'app', 'api', 'users', '[id]'))
      ..createSync(recursive: true);
    File(p.join(nextDir.path, 'route.ts')).writeAsStringSync('''
export async function GET(req: Request) { return Response.json({}); }
export async function DELETE(req: Request) { return Response.json({}); }
''');
    final nestDir = Directory(p.join(tempDir.path, 'src', 'orders'))
      ..createSync(recursive: true);
    File(p.join(nestDir.path, 'orders.controller.ts')).writeAsStringSync('''
@Controller('orders')
export class OrdersController {
  @Get(':id')
  findOne() {}
}
''');

    // Go
    File(p.join(tempDir.path, 'go.mod')).writeAsStringSync('module example.com/app\nrequire github.com/gin-gonic/gin v1.10.0\n');
    File(p.join(tempDir.path, 'main.go')).writeAsStringSync('''
package main
func main() {
  r.GET("/ping", pingHandler)
}
''');

    // Rust
    File(p.join(tempDir.path, 'Cargo.toml')).writeAsStringSync('[package]\nname = "demo"\n[dependencies]\naxum = "0.7"\n');
    Directory(p.join(tempDir.path, 'src')).createSync(recursive: true);
    File(p.join(tempDir.path, 'src', 'main.rs')).writeAsStringSync('''
#[get("/health")]
async fn health() {}
''');

    // Spring Boot
    File(p.join(tempDir.path, 'pom.xml')).writeAsStringSync('<project></project>');
    File(p.join(tempDir.path, 'UserController.java')).writeAsStringSync('''
@RestController
@RequestMapping("/v1/items")
public class UserController {
  @GetMapping("/{itemId}")
  public void getItem() {}
}
''');

    // Flask
    File(p.join(tempDir.path, 'requirements.txt')).writeAsStringSync('flask>=3.0\n');
    File(p.join(tempDir.path, 'flask_app.py')).writeAsStringSync('''
from flask import Flask
app = Flask(__name__)
@app.route("/status", methods=["GET", "POST"])
def status():
    return "ok"
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.detectedStacks, containsAll(['Next.js', 'NestJS', 'Go', 'Rust', 'JVM', 'Flask']));
    final paths = report.operations.map((o) => '${o.method} ${o.path}').toList();
    expect(paths, containsAll([
      'GET /api/users/:id',
      'DELETE /api/users/:id',
      'GET /orders/:id',
      'GET /ping',
      'GET /health',
      'GET /v1/items/{itemId}',
      'GET /status',
      'POST /status',
    ]));
  });

  test('Flutter GoRouter INSPECT & Melos list_packages pass generated smoke test', () async {
    File(p.join(tempDir.path, 'melos.yaml')).writeAsStringSync('''
name: nav_workspace
packages:
  - apps/**
''');
    final appDir = Directory(p.join(tempDir.path, 'apps', 'client'))
      ..createSync(recursive: true);
    File(p.join(appDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: client
dependencies:
  flutter:
    sdk: flutter
  go_router: ^14.0.0
''');
    Directory(p.join(appDir.path, 'lib')).createSync(recursive: true);
    File(p.join(appDir.path, 'lib', 'router.dart')).writeAsStringSync('''
final router = GoRouter(routes: [
  GoRoute(path: '/home'),
  GoRoute(path: '/settings/:tab'),
]);
''');

    final report = ProjectScanner().scan(tempDir.path);
    expect(report.operations.map((o) => o.toolName), containsAll([
      'melos_list_packages',
      'flutter_list_routes',
    ]));

    // Smoke test only INSPECT tools (plus mock-safe behavior) by enabling only INSPECT tools
    final inspectOnly = report.copyWith(
      operations: report.operations
          .map((o) => o.copyWith(enabled: o.method == 'INSPECT'))
          .toList(),
    );
    final artifacts = McpServerGenerator().generate(inspectOnly);
    final smokeResult = await Process.run(
      Platform.resolvedExecutable,
      ['run', artifacts.smokeTestFile],
      workingDirectory: artifacts.outputDir,
    );
    expect(smokeResult.exitCode, equals(0), reason: '${smokeResult.stdout}\n${smokeResult.stderr}');
    expect(smokeResult.stdout.toString(), contains('All 2 enabled tool smoke checks passed!'));
  });

  test('Generated DB query tool validates columns and executes live SQLite when sqlite3 is present', () async {
    File(p.join(tempDir.path, 'schema.sql')).writeAsStringSync('''
CREATE TABLE items (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL
);
''');
    final report = ProjectScanner().scan(tempDir.path);
    final artifacts = McpServerGenerator().generate(report);

    final hasSqlite3 = (await Process.run('sqlite3', ['--version'])).exitCode == 0;
    if (!hasSqlite3) return;

    final dbPath = p.join(tempDir.path, 'test.db');
    final seedRes = await Process.run('sqlite3', [
      dbPath,
      "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL); INSERT INTO items (id, name) VALUES (1, 'Widget');",
    ]);
    expect(seedRes.exitCode, equals(0), reason: seedRes.stderr.toString());

    final proc = await Process.start(
      Platform.resolvedExecutable,
      ['run', artifacts.serverFile],
      environment: {...Platform.environment, 'SQLITE_DB_PATH': dbPath},
    );
    try {
      final lines = proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).asBroadcastStream();
      proc.stdin.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'query_items',
          'arguments': {'filter_name': 'Widget'},
        },
      }));
      final respLine = await lines.first.timeout(const Duration(seconds: 10));
      final resp = jsonDecode(respLine) as Map<String, dynamic>;
      final payload = jsonDecode(resp['result']['content'][0]['text'] as String) as Map<String, dynamic>;
      expect(payload['executed'], isTrue);
      expect(payload['rows'], equals([{'id': 1, 'name': 'Widget'}]));
    } finally {
      proc.kill();
    }
  });
}
