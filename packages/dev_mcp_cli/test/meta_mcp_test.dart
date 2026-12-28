import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_cli/dev_mcp_cli.dart';
import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempProject;

  setUp(() {
    tempProject = Directory.systemTemp.createTempSync('dev_mcp_meta_test_');
  });

  tearDown(() {
    if (tempProject.existsSync()) tempProject.deleteSync(recursive: true);
  });

  test('MetaMcpServer lets AI coding agents scan, register custom rules, generate, check drift, and smoke test', () async {
    File(p.join(tempProject.path, 'README.md')).writeAsStringSync('# Unstandardized Repo\n');
    File(p.join(tempProject.path, 'custom_worker.zig')).writeAsStringSync('pub fn main() void {}\n');

    final server = MetaMcpServer(defaultProjectPath: tempProject.path);

    // 1. Initialize & list tools
    final init = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    expect(init!['result']['serverInfo']['name'], equals('dev-mcp-control-plane'));

    final listRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final toolNames = (listRes!['result']['tools'] as List<dynamic>)
        .map((t) => t['name'])
        .toList();
    expect(
      toolNames,
      containsAll([
        'scan_project',
        'scaffold_structure',
        'register_custom_rule',
        'generate_mcp_server',
        'check_mcp_drift',
        'run_mcp_smoke_test',
      ]),
    );

    // 2. Scan unstandardized repo
    final scanRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {'name': 'scan_project', 'arguments': {}},
    });
    final scanPayload = jsonDecode(
      scanRes!['result']['content'][0]['text'] as String,
    ) as Map<String, dynamic>;
    expect(scanPayload['unstandardizedFallbackActive'], isTrue);

    // 3. AI agent registers a custom HTTP tool into .dev-mcp/rules.yaml
    final regRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'register_custom_rule',
        'arguments': {
          'kind': 'http',
          'toolName': 'get_worker_health',
          'method': 'GET',
          'routePath': '/worker/health',
          'summary': 'Check worker health',
          'safety': 'readOnly',
          'regenerate': true,
        },
      },
    });
    expect(regRes!['result']['isError'], isFalse);
    final regPayload = jsonDecode(
      regRes['result']['content'][0]['text'] as String,
    ) as Map<String, dynamic>;
    expect(
      File(regPayload['rulesFile'] as String).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(tempProject.path, '.dev-mcp', 'AGENTS.md')).existsSync(),
      isTrue,
    );

    // 4. Drift check passes immediately after generation
    final driftRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': {'name': 'check_mcp_drift', 'arguments': {}},
    });
    final driftPayload = jsonDecode(
      driftRes!['result']['content'][0]['text'] as String,
    ) as Map<String, dynamic>;
    expect(driftPayload['hasDrift'], isFalse);

    // 5. Run generated smoke test via MetaMcpServer
    final smokeRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 6,
      'method': 'tools/call',
      'params': {'name': 'run_mcp_smoke_test', 'arguments': {}},
    });
    final smokePayload = jsonDecode(
      smokeRes!['result']['content'][0]['text'] as String,
    ) as Map<String, dynamic>;
    expect(smokePayload['passed'], isTrue, reason: '${smokePayload['stdout']}\n${smokePayload['stderr']}');

    // 6. Audit generated MCP server via MetaMcpServer
    final auditRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 7,
      'method': 'tools/call',
      'params': {'name': 'audit_mcp_server', 'arguments': {}},
    });
    final auditPayload = jsonDecode(
      auditRes!['result']['content'][0]['text'] as String,
    ) as Map<String, dynamic>;
    expect(auditPayload['passed'], isTrue);
    expect(auditPayload['score'], equals(100));
  });

  test('UiServer exposes agentsGuide, metaMcpConfigs, and /api/audit endpoint', () async {
    File(p.join(tempProject.path, 'README.md')).writeAsStringSync('# Demo\n');
    File(p.join(tempProject.path, 'worker.lua')).writeAsStringSync('print(1)\n');

    final ui = UiServer(initialProjectPath: tempProject.path);
    await ui.start(port: 0);
    final baseUrl = 'http://127.0.0.1:${ui.port}';
    try {
      final stateResp = await http.get(Uri.parse('$baseUrl/api/state'));
      expect(stateResp.statusCode, equals(200));
      final stateJson = jsonDecode(stateResp.body) as Map<String, dynamic>;
      expect(stateJson['agentsGuide'], contains('AI Agent Guide'));
      expect(
        (stateJson['metaMcpConfigs'] as Map).keys,
        containsAll(['meta_mcp_cursor_claude.json', 'meta_mcp_vscode.json']),
      );

      final genResp = await http.post(
        Uri.parse('$baseUrl/api/generate'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({}),
      );
      expect(genResp.statusCode, equals(200));

      final auditResp = await http.post(
        Uri.parse('$baseUrl/api/audit'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({}),
      );
      expect(auditResp.statusCode, equals(200));
      final auditJson = jsonDecode(auditResp.body) as Map<String, dynamic>;
      expect(auditJson['passed'], isTrue);
      expect(auditJson['score'], equals(100));
    } finally {
      await ui.stop();
    }
  });

  test('AiDiscoveryService includes non-standard routes/scripts/docs in snapshot while masking secrets', () {
    File(p.join(tempProject.path, '.env')).writeAsStringSync('SECRET=hidden_value\n');
    File(p.join(tempProject.path, 'README.md')).writeAsStringSync('# Custom App\n');
    Directory(p.join(tempProject.path, 'handlers')).createSync();
    File(p.join(tempProject.path, 'handlers', 'custom_routes.lua')).writeAsStringSync('-- route /v1/ping\n');

    final ai = AiDiscoveryService();
    final snapshot = ai.buildSafeProjectSnapshot(tempProject);
    final snippets = Map<String, String>.from(snapshot['fileSnippets'] as Map);

    expect(snippets.keys, containsAll(['README.md', 'handlers/custom_routes.lua']));
    expect(jsonEncode(snapshot), isNot(contains('hidden_value')));

    final baseReport = ProjectScanner().scan(tempProject.path);
    expect(ai.needsAiFallback(baseReport), isTrue);
  });

  test('IdeLinker links and unlinks IDE configs with backup creation', () {
    File(p.join(tempProject.path, 'app.js')).writeAsStringSync("const app = require('express')(); app.get('/ping', (req,res)=>res.send('ok'));");
    final report = ProjectScanner().scan(tempProject.path);
    McpServerGenerator().generate(report);

    final customCursorConfig = File(p.join(tempProject.path, '.cursor', 'mcp.json'));
    customCursorConfig.parent.createSync(recursive: true);
    customCursorConfig.writeAsStringSync('{"mcpServers":{"existing":{"command":"node"}}}');

    final linker = IdeLinker();
    final linkRes = linker.link(
      client: 'cursor',
      projectPath: tempProject.path,
      includeMetaMcp: true,
    );
    expect(linkRes.action, equals('linked'));
    expect(linkRes.backupPath, isNotNull);
    expect(File(linkRes.backupPath!).existsSync(), isTrue);

    final parsed = jsonDecode(customCursorConfig.readAsStringSync()) as Map<String, dynamic>;
    final servers = parsed['mcpServers'] as Map<String, dynamic>;
    expect(servers.keys, containsAll(['existing', linkRes.serverKey, 'dev-mcp-control-plane']));

    final unlinkRes = linker.unlink(
      client: 'cursor',
      projectPath: tempProject.path,
    );
    expect(unlinkRes.action, equals('unlinked'));
    final afterUnlink = jsonDecode(customCursorConfig.readAsStringSync()) as Map<String, dynamic>;
    expect((afterUnlink['mcpServers'] as Map).containsKey(linkRes.serverKey), isFalse);
  });

  test('MetaMcpServer scaffold_custom_handler, run_mcp_evals, and UiServer activity/replay/eval endpoints', () async {
    File(p.join(tempProject.path, 'app.js')).writeAsStringSync("const app = require('express')(); app.get('/items', (req,res)=>res.json([]));");

    final server = MetaMcpServer(defaultProjectPath: tempProject.path);
    final handlerRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 10,
      'method': 'tools/call',
      'params': {
        'name': 'scaffold_custom_handler',
        'arguments': {
          'toolName': 'ping_handler',
          'runtime': 'dart',
          'safety': 'readOnly',
          'code': 'void main() { print("pong"); }',
          'regenerate': true,
        },
      },
    });
    expect(handlerRes!['result']['isError'], isFalse);
    expect(File(p.join(tempProject.path, '.dev-mcp', 'handlers', 'ping_handler.dart')).existsSync(), isTrue);

    final evalRes = await server.handleJsonRpc({
      'jsonrpc': '2.0',
      'id': 11,
      'method': 'tools/call',
      'params': {
        'name': 'run_mcp_evals',
        'arguments': {'modes': ['flat', 'lazy']},
      },
    });
    final evalPayload = jsonDecode(evalRes!['result']['content'][0]['text'] as String) as Map<String, dynamic>;
    expect((evalPayload['results'] as Map).keys, containsAll(['flat', 'lazy']));

    // UiServer activity, replay, and eval
    final ui = UiServer(initialProjectPath: tempProject.path);
    await ui.start(port: 0);
    final baseUrl = 'http://127.0.0.1:${ui.port}';
    try {
      await http.post(Uri.parse('$baseUrl/api/mcp/start'), headers: {'Content-Type': 'application/json'}, body: '{}');
      await http.post(
        Uri.parse('$baseUrl/api/mcp/call'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'name': 'ping_handler', 'arguments': {}}),
      );

      final activityResp = await http.get(Uri.parse('$baseUrl/api/activity'));
      expect(activityResp.statusCode, equals(200));
      final entries = jsonDecode(activityResp.body)['entries'] as List<dynamic>;
      expect(entries, isNotEmpty);
      expect(entries.first['toolName'], equals('ping_handler'));

      final replayResp = await http.post(
        Uri.parse('$baseUrl/api/replay'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'toolName': 'ping_handler', 'arguments': {}}),
      );
      expect(replayResp.statusCode, equals(200));

      final apiEvalResp = await http.post(
        Uri.parse('$baseUrl/api/eval'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'modes': ['flat', 'lazy']}),
      );
      expect(apiEvalResp.statusCode, equals(200));
      expect((jsonDecode(apiEvalResp.body)['results'] as Map).keys, contains('lazy'));

      // UiServer export-openapi, rules GET/PUT, and dryRun link
      final oaResp = await http.post(
        Uri.parse('$baseUrl/api/export-openapi'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'write': true}),
      );
      expect(oaResp.statusCode, equals(200));
      expect(jsonDecode(oaResp.body)['yaml'], contains('openapi: 3.0.3'));

      final putRuleResp = await http.put(
        Uri.parse('$baseUrl/api/rules'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'kind': 'http',
          'toolName': 'get_status_ui',
          'method': 'GET',
          'routePath': '/ui-status',
          'safety': 'readOnly',
        }),
      );
      expect(putRuleResp.statusCode, equals(200));
      expect(jsonDecode(putRuleResp.body)['yaml'], contains('get_status_ui'));

      final linkResp = await http.post(
        Uri.parse('$baseUrl/api/link'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'client': 'cursor', 'dryRun': true}),
      );
      expect(linkResp.statusCode, equals(200));
      expect(jsonDecode(linkResp.body)['dryRun'], isTrue);
    } finally {
      await ui.stop();
    }
  });

  test('ProjectWatcher detects drift and auto-regenerates while preserving toggles', () {
    File(p.join(tempProject.path, 'app.js')).writeAsStringSync(
      "const app = require('express')(); app.get('/v1/a', (req,res)=>res.send('a'));",
    );

    final watcher = ProjectWatcher();
    final first = watcher.checkAndRegenerateOnce(tempProject.path);
    expect(first.regenerated, isTrue);
    expect(first.operationCount, equals(1));

    // No change -> no regeneration
    final second = watcher.checkAndRegenerateOnce(tempProject.path);
    expect(second.regenerated, isFalse);

    // Add a new route -> auto-regenerates
    File(p.join(tempProject.path, 'app.js')).writeAsStringSync(
      "const app = require('express')(); app.get('/v1/a', (req,res)=>res.send('a')); app.get('/v1/b', (req,res)=>res.send('b'));",
    );
    final third = watcher.checkAndRegenerateOnce(tempProject.path);
    expect(third.regenerated, isTrue);
    expect(third.operationCount, equals(2));
  });

  test('WorkspaceGateway aggregates multiple repos into namespaced tools and routes calls', () async {
    final apiDir = Directory(p.join(tempProject.path, 'api'))..createSync();
    File(p.join(apiDir.path, 'app.js')).writeAsStringSync(
      "const app = require('express')(); app.get('/users', (req,res)=>res.json([]));",
    );
    final workerDir = Directory(p.join(tempProject.path, 'worker'))..createSync();
    File(p.join(workerDir.path, 'README.md')).writeAsStringSync('# Worker Repo\n');
    File(p.join(workerDir.path, 'job.lua')).writeAsStringSync('print("job")\n');

    final gateway = WorkspaceGateway();
    await gateway.start([
      GatewayRepoEntry(alias: 'api', projectPath: apiDir.path),
      GatewayRepoEntry(alias: 'worker', projectPath: workerDir.path),
    ]);

    try {
      final listRes = await gateway.handleJsonRpc({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      final names = (listRes!['result']['tools'] as List<dynamic>)
          .map((t) => t['name'] as String)
          .toList();
      expect(names, containsAll(['api__list_users', 'worker__inspect_project_overview']));

      final callRes = await gateway.handleJsonRpc({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'worker__inspect_project_overview', 'arguments': {}},
      });
      expect(callRes!['result']['isError'], isFalse);
      expect(callRes['result']['content'][0]['text'], contains('Lua'));
    } finally {
      await gateway.stop();
    }
  });
}
