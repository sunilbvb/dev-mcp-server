import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;

/// Connects to any external MCP server (over `stdio` command or HTTP `/mcp` endpoint),
/// fetches its `initialize`, `tools/list`, `resources/list`, and `prompts/list` payloads,
/// and evaluates them with [McpServerAuditor].
class McpAuditRunner {
  McpAuditRunner({
    McpServerAuditor? auditor,
    http.Client? httpClient,
  })  : _auditor = auditor ?? McpServerAuditor(),
        _http = httpClient ?? http.Client();

  final McpServerAuditor _auditor;
  final http.Client _http;

  /// Audits an MCP HTTP endpoint (e.g. `http://127.0.0.1:3333/mcp`).
  Future<McpAuditReport> auditHttp(
    Uri endpoint, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    Future<Map<String, dynamic>> rpc(Map<String, dynamic> payload) async {
      final res = await _http
          .post(
            endpoint,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      if (res.statusCode >= 400) {
        throw StateError('HTTP ${res.statusCode} from $endpoint: ${res.body}');
      }
      return jsonDecode(res.body) as Map<String, dynamic>;
    }

    return _collectAndAudit(rpc);
  }

  /// Audits any MCP `stdio` command (e.g. `executable = 'dart'`, `args = ['run', 'server.dart']`).
  Future<McpAuditReport> auditStdio({
    required String executable,
    List<String> args = const [],
    String? workingDirectory,
    Map<String, String>? environment,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final proc = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: {...Platform.environment, ...?environment},
      runInShell: Platform.isWindows,
    );

    final pending = <int, Completer<Map<String, dynamic>>>{};
    final stderrBuf = StringBuffer();

    final stdoutSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.trim().isEmpty) return;
      try {
        final decoded = jsonDecode(line) as Map<String, dynamic>;
        final id = decoded['id'];
        if (id is int && pending.containsKey(id)) {
          pending.remove(id)!.complete(decoded);
        }
      } catch (_) {}
    });

    final stderrSub = proc.stderr.transform(utf8.decoder).listen(stderrBuf.write);

    Future<Map<String, dynamic>> rpc(Map<String, dynamic> payload) async {
      final id = payload['id'] as int;
      final completer = Completer<Map<String, dynamic>>();
      pending[id] = completer;
      proc.stdin.writeln(jsonEncode(payload));
      return completer.future.timeout(
        timeout,
        onTimeout: () {
          pending.remove(id);
          throw TimeoutException(
            'MCP stdio call ${payload['method']} timed out. stderr: $stderrBuf',
          );
        },
      );
    }

    try {
      return await _collectAndAudit(rpc);
    } finally {
      await stdoutSub.cancel();
      await stderrSub.cancel();
      proc.kill();
    }
  }

  Future<McpAuditReport> _collectAndAudit(
    Future<Map<String, dynamic>> Function(Map<String, dynamic>) rpc,
  ) async {
    final initResp = await rpc({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2024-11-05',
        'clientInfo': {'name': 'dev-mcp-auditor', 'version': '0.1.0'},
        'capabilities': {},
      },
    });
    final initResult =
        (initResp['result'] as Map?)?.cast<String, dynamic>() ?? const {};
    final caps =
        (initResult['capabilities'] as Map?)?.cast<String, dynamic>() ?? const {};

    final toolsResp = await rpc({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final tools = ((toolsResp['result']?['tools'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    var resources = const <Map<String, dynamic>>[];
    if (caps.containsKey('resources')) {
      try {
        final resResp = await rpc({
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'resources/list',
        });
        resources = ((resResp['result']?['resources'] as List<dynamic>?) ??
                const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      } catch (_) {}
    }

    var prompts = const <Map<String, dynamic>>[];
    if (caps.containsKey('prompts')) {
      try {
        final promptResp = await rpc({
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'prompts/list',
        });
        prompts =
            ((promptResp['result']?['prompts'] as List<dynamic>?) ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
      } catch (_) {}
    }

    return _auditor.audit(
      initializeResult: initResult,
      tools: tools,
      resources: resources,
      prompts: prompts,
    );
  }
}
