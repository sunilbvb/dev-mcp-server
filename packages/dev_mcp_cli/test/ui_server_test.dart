import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_cli/dev_mcp_cli.dart';
import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempProject;
  late HttpServer mockNotesApi;
  late UiServer uiServer;
  late String baseUrl;

  setUp(() async {
    tempProject = Directory.systemTemp.createTempSync('dev_mcp_cli_test_');

    // Start a tiny real HTTP server representing the user's running Notes API.
    mockNotesApi = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mockNotesApi.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/notes' && req.method == 'GET') {
        req.response.write(jsonEncode([
          {'id': '1', 'title': 'Buy milk', 'pinned': true},
        ]));
      } else {
        req.response.write(jsonEncode({'ok': true}));
      }
      await req.response.close();
    });

    File(p.join(tempProject.path, 'app.js')).writeAsStringSync('''
const express = require('express');
const app = express();
// List all notes
app.get('/notes', (req, res) => res.json([]));
// Delete a note
app.delete('/notes/:id', (req, res) => res.status(204).end());
app.listen(${mockNotesApi.port});
''');

    uiServer = UiServer();
    await uiServer.start(port: 0);
    baseUrl = 'http://127.0.0.1:${uiServer.port}';
  });

  tearDown(() async {
    await uiServer.stop();
    await mockNotesApi.close();
    if (tempProject.existsSync()) tempProject.deleteSync(recursive: true);
  });

  test('UiServer full workflow: scan -> generate -> smoke-test -> bridge call -> chat -> check', () async {
    // 1. Scan
    final scanResp = await http.post(
      Uri.parse('$baseUrl/api/scan'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': tempProject.path}),
    );
    expect(scanResp.statusCode, equals(200));
    final scanData = jsonDecode(scanResp.body) as Map<String, dynamic>;
    expect(scanData['report']['summary']['total'], equals(2));
    expect(scanData['report']['summary']['enabled'], equals(1));

    // 2. Generate
    final genResp = await http.post(
      Uri.parse('$baseUrl/api/generate'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({}),
    );
    expect(genResp.statusCode, equals(200));

    // 3. Smoke test
    final smokeResp = await http.post(
      Uri.parse('$baseUrl/api/smoke-test'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({}),
    );
    expect(smokeResp.statusCode, equals(200));
    expect(jsonDecode(smokeResp.body)['passed'], isTrue);

    // 4. Start MCP bridge and list/call tools
    final startResp = await http.post(
      Uri.parse('$baseUrl/api/mcp/start'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'baseUrl': 'http://127.0.0.1:${mockNotesApi.port}'}),
    );
    expect(startResp.statusCode, equals(200));
    final tools = jsonDecode(startResp.body)['tools'] as List<dynamic>;
    expect(tools.map((t) => t['name']), contains('list_notes'));

    final callResp = await http.post(
      Uri.parse('$baseUrl/api/mcp/call'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': 'list_notes', 'arguments': {}}),
    );
    expect(callResp.statusCode, equals(200));
    final callJson = jsonDecode(callResp.body) as Map<String, dynamic>;
    final toolText = callJson['response']['result']['content'][0]['text'] as String;
    expect(toolText, contains('Buy milk'));

    // 5. Offline chat
    final chatResp = await http.post(
      Uri.parse('$baseUrl/api/chat'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'message': 'list notes'}),
    );
    expect(chatResp.statusCode, equals(200));
    expect(jsonDecode(chatResp.body)['reply'], contains('Buy milk'));

    // 6. Drift check (clean)
    final checkResp = await http.post(
      Uri.parse('$baseUrl/api/check'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({}),
    );
    expect(checkResp.statusCode, equals(200));
    expect(jsonDecode(checkResp.body)['drift']['hasDrift'], isFalse);
  });

  test('UiServer previews and applies structure templates on an empty project', () async {
    final emptyDir = Directory.systemTemp.createTempSync('dev_mcp_empty_test_');
    try {
      final scanResp = await http.post(
        Uri.parse('$baseUrl/api/scan'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'path': emptyDir.path}),
      );
      expect(scanResp.statusCode, equals(200));
      final scanJson = jsonDecode(scanResp.body) as Map<String, dynamic>;
      expect(scanJson['report']['operations'], isEmpty);
      expect(scanJson['report']['profile']['suggestions'], isNotEmpty);

      final previewResp = await http.post(
        Uri.parse('$baseUrl/api/structure/preview'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'path': emptyDir.path,
          'templateId': 'openapi-starter',
        }),
      );
      expect(previewResp.statusCode, equals(200));
      expect(jsonDecode(previewResp.body)['createCount'], greaterThan(0));

      final applyResp = await http.post(
        Uri.parse('$baseUrl/api/structure/apply'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'path': emptyDir.path,
          'templateId': 'openapi-starter',
        }),
      );
      expect(applyResp.statusCode, equals(200));
      final applyJson = jsonDecode(applyResp.body) as Map<String, dynamic>;
      final ops = applyJson['report']['operations'] as List<dynamic>;
      expect(ops.map((o) => o['toolName']), contains('get_health'));
    } finally {
      if (emptyDir.existsSync()) emptyDir.deleteSync(recursive: true);
    }
  });

  test('AiDiscoveryService builds secret-safe snapshots and classifies discovered tools', () async {
    final customDir = Directory.systemTemp.createTempSync('dev_mcp_ai_test_');
    try {
      File(p.join(customDir.path, '.env')).writeAsStringSync('SECRET_TOKEN=do_not_send\n');
      File(p.join(customDir.path, 'server.custom')).writeAsStringSync('custom server');
      File(p.join(customDir.path, 'Makefile')).writeAsStringSync('all:\n\techo hi\n');

      final mockHttp = MockClient((req) async {
        expect(req.body, isNot(contains('do_not_send')));
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'detectedStacks': ['CustomRPC'],
                        'architectureHints': ['rpc-service'],
                        'operations': [
                          {
                            'toolName': 'get_metrics',
                            'kind': 'http',
                            'method': 'GET',
                            'path': '/metrics',
                            'summary': 'Fetch service metrics',
                            'description': 'Returns metrics',
                          },
                          {
                            'toolName': 'delete_cache',
                            'kind': 'http',
                            'method': 'DELETE',
                            'path': '/cache',
                            'summary': 'Clear cache',
                            'description': 'Clears cache',
                          },
                        ],
                      }),
                    },
                  ],
                },
              },
            ],
          }),
          200,
        );
      });

      final ai = AiDiscoveryService(httpClient: mockHttp);
      final base = ProjectScanner().scan(customDir.path);
      final enriched = await ai.discover(
        rootDir: customDir,
        baseReport: base,
        geminiApiKey: 'test-key',
      );

      expect(enriched.detectedStacks, contains('CustomRPC'));
      final getMetrics = enriched.operations.firstWhere((o) => o.toolName == 'get_metrics');
      expect(getMetrics.safety, equals(OperationSafety.readOnly));
      expect(getMetrics.enabled, isTrue);

      final deleteCache = enriched.operations.firstWhere((o) => o.toolName == 'delete_cache');
      expect(deleteCache.safety, equals(OperationSafety.destructive));
      expect(deleteCache.enabled, isFalse);
      expect(deleteCache.requiresConfirmation, isTrue);
    } finally {
      if (customDir.existsSync()) customDir.deleteSync(recursive: true);
    }
  });
}
