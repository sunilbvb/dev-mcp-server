import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'runtime_utils.dart';

/// Bridges HTTP/UI calls to a generated MCP server running over `stdio`.
class McpBridge {
  Process? _process;
  StreamIterator<String>? _stdoutLines;
  int _nextId = 1;
  String? _activeServerFile;
  Future<void> _queue = Future.value();

  bool get isRunning => _process != null;
  String? get activeServerFile => _activeServerFile;

  Future<Map<String, dynamic>> start({
    required String serverFile,
    required String baseUrl,
    Map<String, String> env = const {},
  }) async {
    await stop();

    final process = await Process.start(
      resolveDartExecutable(),
      ['run', serverFile],
      environment: {
        ...Platform.environment,
        'BASE_URL': baseUrl,
        ...env,
      },
    );

    _process = process;
    _activeServerFile = serverFile;
    _stdoutLines = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );

    // Drain stderr silently so buffers never block.
    process.stderr.transform(utf8.decoder).listen((_) {});

    return sendRpc('initialize', {
      'protocolVersion': '2024-11-05',
      'clientInfo': {'name': 'dev-mcp-inspector', 'version': '0.1.0'},
    });
  }

  Future<void> stop() async {
    await _stdoutLines?.cancel();
    _stdoutLines = null;
    _process?.kill();
    _process = null;
    _activeServerFile = null;
  }

  Future<List<Map<String, dynamic>>> listTools() async {
    final res = await sendRpc('tools/list', const {});
    final result = res['result'] as Map<String, dynamic>? ?? const {};
    final rawTools = result['tools'] as List<dynamic>? ?? const [];
    return rawTools
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<Map<String, dynamic>> callTool(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final payload = {
      'name': name,
      'arguments': arguments,
    };
    final res = await sendRpc('tools/call', payload);
    return {
      'request': {
        'jsonrpc': '2.0',
        'method': 'tools/call',
        'params': payload,
      },
      'response': res,
    };
  }

  Future<Map<String, dynamic>> sendRpc(
    String method,
    Map<String, dynamic> params,
  ) {
    final completer = Completer<Map<String, dynamic>>();
    _queue = _queue.then((_) async {
      try {
        final process = _process;
        final lines = _stdoutLines;
        if (process == null || lines == null) {
          throw StateError('MCP server bridge is not running.');
        }

        final id = _nextId++;
        final request = {
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        };
        process.stdin.writeln(jsonEncode(request));

        final hasNext = await lines.moveNext().timeout(
          const Duration(seconds: 10),
        );
        if (!hasNext) {
          throw StateError('MCP server closed stdout unexpectedly.');
        }
        final decoded = jsonDecode(lines.current) as Map<String, dynamic>;
        completer.complete(decoded);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}
