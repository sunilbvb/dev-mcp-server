import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import '../scanners/dev_loop_profile.dart';
import '../scanners/universal_fallback_scanner.dart';

/// Summary of files produced by [McpServerGenerator].
class GeneratedArtifacts {
  const GeneratedArtifacts({
    required this.outputDir,
    required this.serverFile,
    required this.smokeTestFile,
    required this.reportFile,
    required this.lockFile,
    required this.clientConfigs,
  });

  final String outputDir;
  final String serverFile;
  final String smokeTestFile;
  final String reportFile;
  final String lockFile;
  final Map<String, String> clientConfigs;

  Map<String, dynamic> toJson() => {
        'outputDir': outputDir,
        'serverFile': serverFile,
        'smokeTestFile': smokeTestFile,
        'reportFile': reportFile,
        'lockFile': lockFile,
        'clientConfigs': clientConfigs,
      };
}

/// Generates a standalone, zero-dependency Dart MCP server, smoke test, and IDE configs.
class McpServerGenerator {
  GeneratedArtifacts generate(
    CapabilityReport report, {
    String? outputDir,
  }) {
    final targetDir = Directory(
      outputDir ?? p.join(report.projectPath, '.dev-mcp'),
    );
    targetDir.createSync(recursive: true);

    final binDir = Directory(p.join(targetDir.path, 'bin'))..createSync(recursive: true);
    final testDir = Directory(p.join(targetDir.path, 'test'))..createSync(recursive: true);
    final configsDir = Directory(p.join(targetDir.path, 'configs'))..createSync(recursive: true);
    // Preserve custom user/AI handlers across regenerations.
    Directory(p.join(targetDir.path, 'handlers')).createSync(recursive: true);

    final pubspecFile = File(p.join(targetDir.path, 'pubspec.yaml'));
    pubspecFile.writeAsStringSync(_renderPubspec(report));

    final reportFile = File(p.join(targetDir.path, 'capability-report.json'));
    reportFile.writeAsStringSync(report.toPrettyJson());

    final lockFile = File(p.join(targetDir.path, 'capability-report.lock.json'));
    lockFile.writeAsStringSync(report.toPrettyJson());

    final serverFile = File(p.join(binDir.path, 'server.dart'));
    serverFile.writeAsStringSync(_renderServerCode(report));

    final smokeTestFile = File(p.join(testDir.path, 'smoke_test.dart'));
    smokeTestFile.writeAsStringSync(_renderSmokeTest(report));

    final configs = buildClientConfigs(report, targetDir.path);
    for (final entry in configs.entries) {
      File(p.join(configsDir.path, entry.key)).writeAsStringSync(entry.value);
    }

    File(p.join(targetDir.path, 'Dockerfile')).writeAsStringSync(_renderDockerfile());
    File(p.join(targetDir.path, 'README.md')).writeAsStringSync(_renderReadme(report, targetDir.path));
    File(p.join(targetDir.path, 'AGENTS.md')).writeAsStringSync(_renderAgentsMd(report, targetDir.path));

    return GeneratedArtifacts(
      outputDir: targetDir.path,
      serverFile: serverFile.path,
      smokeTestFile: smokeTestFile.path,
      reportFile: reportFile.path,
      lockFile: lockFile.path,
      clientConfigs: configs,
    );
  }

  /// Generates ready-to-paste client configs without needing to touch disk.
  Map<String, String> buildClientConfigs(
    CapabilityReport report,
    String outputDir,
  ) {
    final serverPath = p.join(outputDir, 'bin', 'server.dart');
    final serverKey = _safeIdentifier(report.projectName);
    final envMap = <String, String>{
      'BASE_URL': report.baseUrl,
      if (report.authEnvVar.isNotEmpty) report.authEnvVar: '<SET_YOUR_${report.authEnvVar}>',
    };

    const encoder = JsonEncoder.withIndent('  ');

    final claudeConfig = encoder.convert({
      'mcpServers': {
        serverKey: {
          'command': 'dart',
          'args': ['run', serverPath],
          'env': envMap,
        },
      },
    });

    final cursorConfig = encoder.convert({
      'mcpServers': {
        serverKey: {
          'command': 'dart',
          'args': ['run', serverPath],
          'env': envMap,
        },
      },
    });

    final vscodeConfig = encoder.convert({
      'servers': {
        serverKey: {
          'type': 'stdio',
          'command': 'dart',
          'args': ['run', serverPath],
          'env': envMap,
        },
      },
    });

    return {
      'claude_desktop_config.json': claudeConfig,
      'cursor_mcp.json': cursorConfig,
      'vscode_mcp.json': vscodeConfig,
    };
  }

  /// Generates ready-to-paste client configs for connecting an AI coding agent
  /// to `dev-mcp mcp` (the Meta-MCP control plane) for [projectPath].
  Map<String, String> buildMetaMcpConfigs(String projectPath) {
    const encoder = JsonEncoder.withIndent('  ');
    final mcpConfig = encoder.convert({
      'mcpServers': {
        'dev-mcp-control-plane': {
          'command': 'dev-mcp',
          'args': ['mcp', projectPath],
        },
      },
    });
    final vscodeConfig = encoder.convert({
      'servers': {
        'dev-mcp-control-plane': {
          'type': 'stdio',
          'command': 'dev-mcp',
          'args': ['mcp', projectPath],
        },
      },
    });
    return {
      'meta_mcp_cursor_claude.json': mcpConfig,
      'meta_mcp_vscode.json': vscodeConfig,
    };
  }

  /// Renders the AI agent guide (`AGENTS.md`) for [report] without writing to disk.
  String buildAgentsGuide(CapabilityReport report, String outputDir) =>
      _renderAgentsMd(report, outputDir);

  String _renderPubspec(CapabilityReport report) {
    final pkgName = '${_safeIdentifier(report.projectName)}_mcp_server';
    return '''name: $pkgName
description: Auto-generated MCP server for ${report.projectName} by dev-mcp-server.
version: 0.1.0
publish_to: none

environment:
  sdk: ^3.5.0

dev_dependencies:
  test: ^1.25.0
''';
  }

  String _renderServerCode(CapabilityReport report) {
    final enabledOps = report.operations.where((o) => o.enabled).toList();
    final catalogToolsPayload = enabledOps.map(_operationToMcpTool).toList();
    final toolsPayload = report.useLazyTools
        ? _buildLazyMetaTools(enabledOps.length)
        : _buildMcpToolDefinitions(report, enabledOps);
    final routesPayload = enabledOps
        .map((op) => {
              'id': op.id,
              'toolName': op.toolName,
              'method': op.method,
              'path': op.path,
              'safety': op.safety.name,
              'requiresConfirmation': op.requiresConfirmation,
              'groupId': op.groupId,
              'parameters': op.parameters.map((p) => p.toJson()).toList(),
              'metadata': op.metadata,
            })
        .toList();
    final groupsPayload = report.groups
        .where((g) => g.enabled)
        .map((g) => g.toJson())
        .toList();

    final encodedTools = jsonEncode(toolsPayload);
    final encodedCatalogTools = jsonEncode(catalogToolsPayload);
    final encodedRoutes = jsonEncode(routesPayload);
    final encodedGroups = jsonEncode(groupsPayload);
    final detectedStartCmd = DevLoopProfileBuilder.detectStartCommand(
      Directory(report.projectPath),
      report.profile,
    )['display']?.toString() ??
        '';
    final resourcesPayload = _buildMcpResources(report);
    final promptsPayload = _buildMcpPrompts(report);
    final encodedResources = jsonEncode(resourcesPayload);
    final encodedPrompts = jsonEncode(promptsPayload);
    final requiredEnvVars = <String>{
      if (report.authEnvVar.trim().isNotEmpty) report.authEnvVar.trim(),
      ...report.envRequirements.where((e) => e.isSecretLike).map((e) => e.name),
    }.toList()
      ..sort();
    final requiredExecutables = enabledOps
        .where((op) => op.method.toUpperCase() == 'CLI')
        .map((op) => op.metadata['executable']?.toString() ?? '')
        .where((exe) => exe.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    return '''// GENERATED BY dev-mcp-server — DO NOT EDIT MANUALLY.
// Re-generate with: dev-mcp regenerate ${jsonEncode(report.projectPath)}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String serverName = ${jsonEncode('${report.projectName}-mcp')};
const String serverVersion = '0.1.0';
const String defaultBaseUrl = ${jsonEncode(report.baseUrl)};
const String projectRootPath = ${jsonEncode(report.projectPath)};
const String detectedStartCommand = ${jsonEncode(detectedStartCmd)};
const bool useGroupedTools = ${report.useGroupedTools};
const bool useLazyTools = ${report.useLazyTools};
const String authHeaderName = ${jsonEncode(report.authHeaderName)};
const String authEnvVar = ${jsonEncode(report.authEnvVar)};
final String mcpOutputDirPath = File.fromUri(Platform.script).parent.parent.path;
final List<String> requiredEnvVars = List<String>.from(
  jsonDecode(${jsonEncode(jsonEncode(requiredEnvVars))}) as List<dynamic>,
);
final List<String> requiredExecutables = List<String>.from(
  jsonDecode(${jsonEncode(jsonEncode(requiredExecutables))}) as List<dynamic>,
);

final List<Map<String, dynamic>> mcpTools = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedTools)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> catalogTools = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedCatalogTools)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> enabledRoutes = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedRoutes)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> enabledGroups = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedGroups)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> mcpResources = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedResources)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> mcpPrompts = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedPrompts)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

Future<void> main(List<String> args) async {
  _logPreflightWarnings();
  final httpPortIndex = args.indexOf('--port');
  final httpHostIndex = args.indexOf('--host');
  final isHttp = args.contains('--http') || httpPortIndex != -1;
  final port = httpPortIndex != -1 && httpPortIndex + 1 < args.length
      ? int.tryParse(args[httpPortIndex + 1]) ?? 3333
      : 3333;
  final host = httpHostIndex != -1 && httpHostIndex + 1 < args.length
      ? args[httpHostIndex + 1]
      : (Platform.environment['MCP_HOST'] ?? '127.0.0.1');

  if (isHttp) {
    await _runHttpServer(host, port);
  } else {
    await _runStdioServer();
  }
}

Map<String, dynamic> _collectPreflightStatus() {
  final missingEnv = requiredEnvVars
      .where((name) => (Platform.environment[name] ?? '').isEmpty)
      .toList();
  final missingBins =
      requiredExecutables.where((exe) => !_isOnPath(exe)).toList();
  return {
    'missingEnvVars': missingEnv,
    'missingExecutables': missingBins,
  };
}

void _logPreflightWarnings() {
  final status = _collectPreflightStatus();
  final missingEnv = status['missingEnvVars'] as List<String>;
  final missingBins = status['missingExecutables'] as List<String>;
  if (missingEnv.isNotEmpty) {
    stderr.writeln(
      '[\$serverName preflight] Missing env vars: \${missingEnv.join(', ')}',
    );
  }
  if (missingBins.isNotEmpty) {
    stderr.writeln(
      '[\$serverName preflight] Missing CLI binaries on PATH: \${missingBins.join(', ')}',
    );
  }
}

bool _isOnPath(String executable) {
  final pathEnv = Platform.environment['PATH'] ?? '';
  if (pathEnv.isEmpty) return false;
  final sep = Platform.isWindows ? ';' : ':';
  final exts =
      Platform.isWindows ? const ['.exe', '.bat', '.cmd', ''] : const [''];
  for (final dir in pathEnv.split(sep)) {
    if (dir.trim().isEmpty) continue;
    for (final ext in exts) {
      if (File('\$dir\${Platform.pathSeparator}\$executable\$ext').existsSync()) {
        return true;
      }
    }
  }
  return false;
}

Future<void> _runStdioServer() async {
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    try {
      final request = jsonDecode(line) as Map<String, dynamic>;
      final response = await handleJsonRpc(request);
      if (response != null) {
        stdout.writeln(jsonEncode(response));
      }
    } catch (e) {
      stdout.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': -32700, 'message': 'Parse error: \$e'},
      }));
    }
  }
}

final List<HttpResponse> _sseClients = [];
final Map<String, List<DateTime>> _rateLimitBuckets = {};
String? _cachedOAuthToken;
DateTime? _cachedOAuthExpiry;

void _broadcastSseNotification(String method, Map<String, dynamic> params) {
  if (_sseClients.isEmpty) return;
  final payload = 'event: message\\ndata: \${jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params})}\\n\\n';
  for (final client in List<HttpResponse>.from(_sseClients)) {
    try {
      client.write(payload);
    } catch (_) {
      _sseClients.remove(client);
    }
  }
}

bool _checkRateLimit(String clientIp) {
  final limit = int.tryParse(Platform.environment['MCP_RATE_LIMIT_PER_MIN'] ?? '') ?? 0;
  if (limit <= 0) return true;
  final now = DateTime.now().toUtc();
  final cutoff = now.subtract(const Duration(minutes: 1));
  final bucket = _rateLimitBuckets.putIfAbsent(clientIp, () => []);
  bucket.removeWhere((t) => t.isBefore(cutoff));
  if (bucket.length >= limit) return false;
  bucket.add(now);
  return true;
}

Future<void> _runHttpServer(String host, int port) async {
  final bindAddr = host == '0.0.0.0'
      ? InternetAddress.anyIPv4
      : (InternetAddress.tryParse(host) ?? InternetAddress.loopbackIPv4);
  final server = await HttpServer.bind(bindAddr, port);
  stderr.writeln('\$serverName listening on http://\$host:\$port/mcp');
  await for (final req in server) {
    req.response.headers.set('Access-Control-Allow-Origin', '*');
    req.response.headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, Mcp-Session-Id',
    );
    req.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.noContent;
      await req.response.close();
      continue;
    }
    if (req.uri.path == '/health') {
      final preflight = _collectPreflightStatus();
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'status': 'ok',
        'server': serverName,
        'mcpEnv': Platform.environment['MCP_ENV'] ?? 'local',
        'authEnabled': (Platform.environment['MCP_AUTH_TOKEN'] ?? '').isNotEmpty,
        ...preflight,
      }));
      await req.response.close();
      continue;
    }

    final expectedToken = (Platform.environment['MCP_AUTH_TOKEN'] ?? '').trim();
    if (expectedToken.isNotEmpty) {
      final authHeader = req.headers.value('authorization') ?? '';
      if (authHeader != 'Bearer \$expectedToken') {
        req.response.statusCode = HttpStatus.unauthorized;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': 'Unauthorized: valid Bearer MCP_AUTH_TOKEN required.'}));
        await req.response.close();
        continue;
      }
    }

    final clientIp = req.connectionInfo?.remoteAddress.address ?? 'local';
    if (!_checkRateLimit(clientIp)) {
      req.response.statusCode = HttpStatus.tooManyRequests;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'error': 'Rate limit exceeded (MCP_RATE_LIMIT_PER_MIN).'}));
      await req.response.close();
      continue;
    }

    if (req.uri.path == '/mcp' && req.method == 'GET') {
      final sessionId = req.headers.value('mcp-session-id') ??
          DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      req.response.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
      req.response.headers.set('Cache-Control', 'no-cache');
      req.response.headers.set('Mcp-Session-Id', sessionId);
      req.response.bufferOutput = false;
      _sseClients.add(req.response);
      req.response.write(': connected\\n\\n');
      unawaited(req.response.done.whenComplete(() => _sseClients.remove(req.response)).catchError((_) {}));
      continue;
    }

    if (req.uri.path == '/mcp' && req.method == 'POST') {
      final sessionId = req.headers.value('mcp-session-id') ??
          DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      req.response.headers.set('Mcp-Session-Id', sessionId);
      final timeoutMs = int.tryParse(Platform.environment['MCP_REQUEST_TIMEOUT_MS'] ?? '') ?? 30000;
      try {
        final body = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final rpc = await handleJsonRpc(decoded).timeout(Duration(milliseconds: timeoutMs));
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(rpc ?? {'ok': true}));
      } on TimeoutException {
        req.response.statusCode = HttpStatus.gatewayTimeout;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': 'MCP request timed out after \${timeoutMs}ms'}));
      } catch (e) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': 'Invalid JSON-RPC request: \$e'}));
      }
      await req.response.close();
      continue;
    }
    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }
}

Future<Map<String, dynamic>?> handleJsonRpc(Map<String, dynamic> request) async {
  final id = request['id'];
  final method = request['method'] as String? ?? '';
  final params = (request['params'] as Map<String, dynamic>?) ?? const {};

  switch (method) {
    case 'initialize':
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'protocolVersion': '2024-11-05',
          'capabilities': {
            'tools': {'listChanged': true},
            'resources': {'subscribe': false, 'listChanged': false},
            'prompts': {'listChanged': false},
          },
          'serverInfo': {'name': serverName, 'version': serverVersion},
        },
      };
    case 'notifications/initialized':
      return null;
    case 'ping':
      return {'jsonrpc': '2.0', 'id': id, 'result': {}};
    case 'tools/list':
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {'tools': mcpTools},
      };
    case 'tools/call':
      final toolName = params['name'] as String? ?? '';
      final arguments =
          Map<String, dynamic>.from((params['arguments'] as Map?) ?? const {});
      final result = await _dispatchToolCall(toolName, arguments);
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    case 'resources/list':
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'resources': mcpResources
              .map((r) => {
                    'uri': r['uri'],
                    'name': r['name'],
                    'description': r['description'],
                    'mimeType': r['mimeType'],
                  })
              .toList(),
        },
      };
    case 'resources/read':
      final uri = params['uri'] as String? ?? '';
      final found = mcpResources.cast<Map<String, dynamic>?>().firstWhere(
            (r) => r?['uri'] == uri,
            orElse: () => null,
          );
      if (found == null) {
        return {
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32602, 'message': 'Resource not found: \$uri'},
        };
      }
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'contents': [
            {
              'uri': found['uri'],
              'mimeType': found['mimeType'],
              'text': found['text'],
            },
          ],
        },
      };
    case 'prompts/list':
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'prompts': mcpPrompts
              .map((p) => {
                    'name': p['name'],
                    'description': p['description'],
                    'arguments': p['arguments'],
                  })
              .toList(),
        },
      };
    case 'prompts/get':
      final promptName = params['name'] as String? ?? '';
      final foundPrompt = mcpPrompts.cast<Map<String, dynamic>?>().firstWhere(
            (p) => p?['name'] == promptName,
            orElse: () => null,
          );
      if (foundPrompt == null) {
        return {
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32602, 'message': 'Prompt not found: \$promptName'},
        };
      }
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'description': foundPrompt['description'],
          'messages': foundPrompt['messages'],
        },
      };
    default:
      return {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': -32601, 'message': 'Method not found: \$method'},
      };
  }
}

Future<Map<String, dynamic>> _dispatchToolCall(
  String toolName,
  Map<String, dynamic> arguments,
) async {
  final sw = Stopwatch()..start();
  late final Map<String, dynamic> result;
  try {
    if (useLazyTools) {
      if (toolName == 'search_tools') {
        result = _handleLazySearch(arguments);
      } else if (toolName == 'get_tool_schema') {
        result = _handleLazyGetSchema(arguments);
      } else if (toolName == 'invoke_tool') {
        final targetTool = arguments['toolName']?.toString() ?? '';
        final innerArgs = Map<String, dynamic>.from(
          (arguments['arguments'] as Map?) ?? const {},
        );
        result = await _dispatchDirectToolCall(targetTool, innerArgs);
      } else {
        result = await _dispatchDirectToolCall(toolName, arguments);
      }
    } else {
      result = await _dispatchDirectToolCall(toolName, arguments);
    }
  } finally {
    sw.stop();
    _appendAuditLog(
      toolName: toolName,
      arguments: arguments,
      result: result,
      durationMs: sw.elapsedMilliseconds,
    );
  }
  return result;
}

const Set<String> _lazySearchStopWords = {
  'a', 'an', 'the', 'of', 'for', 'to', 'in', 'on', 'at', 'by', 'with', 'from',
  'is', 'are', 'was', 'were', 'be', 'my', 'me', 'i', 'you', 'your', 'this',
  'that', 'these', 'those', 'it', 'and', 'or', 'can', 'could', 'please',
  'show', 'check', 'get', 'list', 'find', 'give', 'tell', 'what', 'which',
  'where', 'how', 'last', 'performed', 'operation', 'operations', 'item', 'items',
  'all', 'any', 'into', 'about', 'does', 'do', 'did',
};

const Map<String, List<String>> _lazySearchSynonyms = {
  'shrunk': ['shrink', 'compress', 'compression', 'size', 'hevc', 'history'],
  'shrink': ['shrink', 'compress', 'compression', 'history'],
  'shrank': ['shrink', 'compress', 'history'],
  'compress': ['shrink', 'compress', 'resize', 'hevc'],
  'compressed': ['shrink', 'compress', 'history'],
  'compression': ['shrink', 'compress', 'history'],
  'log': ['logs', 'log', 'history', 'audit', 'recent', 'diagnostics'],
  'logs': ['logs', 'log', 'history', 'audit', 'recent', 'diagnostics'],
  'history': ['history', 'log', 'logs', 'audit', 'recent'],
  'audit': ['audit', 'history', 'logs', 'log'],
  'background': ['jobs', 'job', 'status', 'progress', 'running', 'indexer', 'batch'],
  'process': ['jobs', 'job', 'status', 'progress', 'running', 'indexer', 'batch'],
  'processes': ['jobs', 'job', 'status', 'progress', 'running', 'indexer', 'batch'],
  'job': ['jobs', 'job', 'status', 'progress', 'running', 'batch'],
  'jobs': ['jobs', 'job', 'status', 'progress', 'running', 'batch'],
  'task': ['jobs', 'job', 'status', 'running'],
  'tasks': ['jobs', 'job', 'status', 'running'],
  'running': ['jobs', 'job', 'status', 'running', 'indexer'],
  'progress': ['jobs', 'status', 'progress', 'indexer'],
  'blank': ['diagnostics', 'missing', 'preview', 'thumbnail', 'full', 'health'],
  'missing': ['diagnostics', 'missing', 'preview', 'original', 'health'],
  'broken': ['diagnostics', 'missing', 'preview', 'health', 'logs'],
  'diagnostic': ['diagnostics', 'health', 'summary', 'stats'],
  'diagnostics': ['diagnostics', 'health', 'summary', 'stats'],
  'health': ['diagnostics', 'health', 'summary', 'wins'],
  'face': ['face', 'faces', 'people', 'person', 'cluster', 'clusters', 'discover'],
  'faces': ['face', 'faces', 'people', 'person', 'cluster', 'clusters', 'discover'],
  'person': ['people', 'person', 'face', 'alias', 'rename', 'tag'],
  'people': ['people', 'person', 'face', 'alias', 'rename', 'tag'],
  'nickname': ['alias', 'rename', 'people', 'tag'],
  'nicknames': ['alias', 'rename', 'people', 'tag'],
  'aliases': ['alias', 'rename', 'people', 'tag'],
  'outfit': ['search', 'nl', 'visual', 'index'],
  'shirt': ['search', 'nl', 'visual', 'index'],
  'tshirt': ['search', 'nl', 'visual', 'index'],
  'color': ['search', 'nl', 'visual', 'index'],
  'blink': ['search', 'nl', 'visual', 'index'],
  'blinking': ['search', 'nl', 'visual', 'index'],
  'smile': ['search', 'nl', 'best', 'moments'],
  'smiling': ['search', 'nl', 'best', 'moments'],
  'album': ['album', 'albums', 'suggestions', 'photos'],
  'albums': ['album', 'albums', 'suggestions', 'photos'],
  'serial': ['photos', 'album', 'sort'],
  'date': ['date', 'dates', 'whatsapp', 'timezone', 'exif'],
  'timezone': ['timezone', 'date', 'shift'],
  'whatsapp': ['whatsapp', 'date', 'rescue'],
  'backup': ['backup', 'vault', 'cloud', 'export'],
  'duplicate': ['duplicate', 'duplicates', 'clusters', 'exact'],
  'duplicates': ['duplicate', 'duplicates', 'clusters', 'exact'],
};

Map<String, dynamic> _handleLazySearch(Map<String, dynamic> arguments) {
  final rawQuery = (arguments['query']?.toString() ?? '').trim().toLowerCase();
  final safetyFilter = (arguments['safety']?.toString() ?? '').trim().toLowerCase();
  final rawLimit = arguments['limit'];
  final maxResults = rawLimit is num ? rawLimit.toInt().clamp(1, 200) : (rawQuery.isEmpty ? 200 : 25);

  final filteredPool = catalogTools.where((t) {
    final ann = (t['annotations'] as Map?) ?? const {};
    if (safetyFilter.isNotEmpty) {
      if (safetyFilter == 'readonly' && ann['readOnlyHint'] != true) return false;
      if (safetyFilter == 'destructive' && ann['destructiveHint'] != true) return false;
      if (safetyFilter == 'write' &&
          (ann['readOnlyHint'] == true || ann['destructiveHint'] == true)) {
        return false;
      }
    }
    return true;
  }).toList();

  if (rawQuery.isEmpty) {
    final all = filteredPool
        .map((t) => {
              'name': t['name'],
              'description': t['description'],
              'annotations': t['annotations'],
            })
        .toList();
    return {
      'isError': false,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'totalCatalogTools': catalogTools.length,
            'matchedCount': all.length,
            'tools': all,
          }),
        },
      ],
    };
  }

  final rawTokens = rawQuery
      .split(RegExp(r'[^a-z0-9_]+'))
      .where((tok) => tok.isNotEmpty)
      .toList();
  final meaningful = rawTokens.where((tok) => !_lazySearchStopWords.contains(tok)).toList();
  final tokens = meaningful.isNotEmpty ? meaningful : rawTokens;

  final scored = <Map<String, Object>>[];
  for (final t in filteredPool) {
    final name = (t['name']?.toString() ?? '').toLowerCase();
    final desc = (t['description']?.toString() ?? '').toLowerCase();
    final ann = (t['annotations'] as Map?) ?? const {};

    double score = 0;
    if (name.contains(rawQuery)) {
      score += 120;
    } else if (desc.contains(rawQuery)) {
      score += 70;
    }

    int tokenHits = 0;
    for (final tok in tokens) {
      final variants = <String>{tok, ...(_lazySearchSynonyms[tok] ?? const [])};
      var matchedDirect = false;
      var matchedSyn = false;
      if (name.contains(tok)) {
        score += 24;
        matchedDirect = true;
      } else if (desc.contains(tok)) {
        score += 12;
        matchedDirect = true;
      } else {
        for (final v in variants) {
          if (v == tok) continue;
          if (name.contains(v)) {
            score += 14;
            matchedSyn = true;
            break;
          } else if (desc.contains(v)) {
            score += 7;
            matchedSyn = true;
            break;
          }
        }
      }
      if (matchedDirect || matchedSyn) tokenHits++;
    }

    if (score <= 0) continue;
    // Coverage bonus so tools matching multiple words from a user question float straight to #1.
    if (tokens.isNotEmpty) {
      score += (tokenHits / tokens.length) * 30;
    }
    if (ann['readOnlyHint'] == true) score += 2;
    scored.add({'score': score, 'tool': t});
  }

  scored.sort((a, b) => (b['score'] as double).compareTo(a['score'] as double));
  final matches = scored
      .take(maxResults)
      .map((entry) {
        final t = entry['tool'] as Map<String, dynamic>;
        return {
          'name': t['name'],
          'description': t['description'],
          'annotations': t['annotations'],
        };
      })
      .toList();

  return {
    'isError': false,
    'content': [
      {
        'type': 'text',
        'text': jsonEncode({
          'totalCatalogTools': catalogTools.length,
          'matchedCount': matches.length,
          'queryTokens': tokens,
          'tools': matches,
        }),
      },
    ],
  };
}

Map<String, dynamic> _handleLazyGetSchema(Map<String, dynamic> arguments) {
  final target = arguments['toolName']?.toString().trim() ?? '';
  final found = catalogTools.cast<Map<String, dynamic>?>().firstWhere(
        (t) => t?['name'] == target,
        orElse: () => null,
      );
  if (found == null) {
    return _toolError('Tool "\$target" not found in enabled catalog.');
  }
  return {
    'isError': false,
    'content': [
      {'type': 'text', 'text': jsonEncode(found)},
    ],
  };
}

Future<Map<String, dynamic>> _dispatchDirectToolCall(
  String toolName,
  Map<String, dynamic> arguments,
) async {
  Map<String, dynamic>? targetRoute;

  if (useGroupedTools && !useLazyTools) {
    final group = enabledGroups.cast<Map<String, dynamic>?>().firstWhere(
          (g) => g?['name'] == toolName,
          orElse: () => null,
        );
    if (group != null) {
      final action = arguments['action']?.toString() ?? '';
      targetRoute = enabledRoutes.cast<Map<String, dynamic>?>().firstWhere(
            (r) => r?['toolName'] == action,
            orElse: () => null,
          );
      if (targetRoute == null) {
        return _toolError(
          'Unknown or disabled action "\$action" for workflow tool "\$toolName".',
        );
      }
    }
  }

  targetRoute ??= enabledRoutes.cast<Map<String, dynamic>?>().firstWhere(
        (r) => r?['toolName'] == toolName,
        orElse: () => null,
      );

  if (targetRoute == null) {
    return _toolError('Unknown or disabled tool: \$toolName');
  }

  final mcpEnv = (Platform.environment['MCP_ENV'] ?? 'local').toLowerCase();
  final allowProdWrites = Platform.environment['MCP_ALLOW_PROD_WRITES'] == 'true';
  final routeSafety = (targetRoute['safety']?.toString() ?? 'write').toLowerCase();
  if ((mcpEnv == 'prod' || mcpEnv == 'production') &&
      !allowProdWrites &&
      routeSafety != 'readonly') {
    return _toolError(
      'MCP_ENV=prod policy lock: "\${targetRoute['toolName']}" (\$routeSafety) is blocked in production. Only readOnly tools are permitted (set MCP_ALLOW_PROD_WRITES=true to override).',
    );
  }

  if (targetRoute['requiresConfirmation'] == true &&
      arguments['confirm'] != true) {
    return {
      'isError': true,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'error': 'Confirmation required: "\${targetRoute['toolName']}" is flagged as destructive. Pass {"confirm": true} to execute.',
            'elicitation': {
              'method': 'elicitation/create',
              'message': 'Approve destructive action "\${targetRoute['toolName']}"?',
              'requestedSchema': {
                'type': 'object',
                'properties': {
                  'confirm': {'type': 'boolean', 'title': 'Confirm destructive action'},
                },
                'required': ['confirm'],
              },
            },
          }),
        },
      ],
    };
  }

  _broadcastSseNotification('notifications/progress', {
    'toolName': targetRoute['toolName'],
    'status': 'running',
  });

  final routeMethod = (targetRoute['method'] as String).toUpperCase();
  if (routeMethod == 'INSPECT') {
    return _executeInspectTool(targetRoute);
  }
  if (routeMethod == 'CLI') {
    return _executeCliCommand(targetRoute, arguments);
  }
  if (routeMethod == 'HANDLER') {
    return _executeCustomHandler(targetRoute, arguments);
  }
  if (routeMethod == 'DEVLOOP') {
    return _executeDevLoopTool(targetRoute, arguments);
  }
  if (routeMethod == 'GRPC') {
    return _executeGrpcCall(targetRoute, arguments);
  }
  if (routeMethod == 'QUERY') {
    return _executeDbQuery(targetRoute, arguments);
  }
  return _executeHttpRoute(targetRoute, arguments);
}

void _appendAuditLog({
  required String toolName,
  required Map<String, dynamic> arguments,
  required Map<String, dynamic> result,
  required int durationMs,
}) {
  try {
    final logFile = File('\$mcpOutputDirPath\${Platform.pathSeparator}audit.jsonl');
    final entry = {
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'toolName': toolName,
      'arguments': _redactSecrets(arguments),
      'isError': result['isError'] == true,
      'durationMs': durationMs,
    };
    logFile.writeAsStringSync(
      '\${jsonEncode(entry)}\\n',
      mode: FileMode.append,
    );
  } catch (_) {}
}

dynamic _redactSecrets(dynamic value) {
  final secretVal = (authEnvVar.isNotEmpty ? Platform.environment[authEnvVar] : null) ?? '';
  if (value is Map) {
    final out = <String, dynamic>{};
    for (final entry in value.entries) {
      final k = entry.key.toString();
      if (RegExp(r'(token|secret|password|passwd|api_?key|auth)', caseSensitive: false)
          .hasMatch(k)) {
        out[k] = '[REDACTED]';
      } else {
        out[k] = _redactSecrets(entry.value);
      }
    }
    return out;
  }
  if (value is List) {
    return value.map(_redactSecrets).toList();
  }
  if (value is String && secretVal.isNotEmpty && value.contains(secretVal)) {
    return value.replaceAll(secretVal, '[REDACTED]');
  }
  return value;
}

Map<String, dynamic> _executeInspectTool(Map<String, dynamic> route) {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final payload = meta['inspectPayload'] ?? meta;
  return {
    'isError': false,
    'content': [
      {'type': 'text', 'text': jsonEncode(payload)},
    ],
  };
}

String _redactTextSecrets(String text) {
  var out = text.replaceAllMapped(
    RegExp(r'(Bearer\\s+)[A-Za-z0-9._\\-~+/=]{6,}', caseSensitive: false),
    (m) => '\${m.group(1)}[REDACTED]',
  );
  for (final key in requiredEnvVars) {
    final val = Platform.environment[key] ?? '';
    if (val.length >= 6) {
      out = out.replaceAll(val, '[REDACTED:\$key]');
    }
  }
  return out;
}

String _truncateOutput(String text) {
  final maxBytes = int.tryParse(Platform.environment['MCP_MAX_OUTPUT_BYTES'] ?? '') ?? 65536;
  if (maxBytes <= 0 || text.length <= maxBytes) return text;
  final omitted = text.length - maxBytes;
  return '\${text.substring(0, maxBytes)}\\n... [truncated \$omitted chars; set MCP_MAX_OUTPUT_BYTES to adjust]';
}

Duration _toolTimeout() {
  final ms = int.tryParse(Platform.environment['MCP_TOOL_TIMEOUT_MS'] ?? '') ?? 30000;
  return Duration(milliseconds: ms.clamp(1000, 300000));
}

String? _validateParamType(String name, String expectedType, dynamic value) {
  if (value == null) return null;
  switch (expectedType.toLowerCase()) {
    case 'integer':
    case 'int':
      if (value is! int && int.tryParse(value.toString()) == null) {
        return 'Parameter "\$name" must be an integer.';
      }
    case 'number':
    case 'double':
    case 'float':
      if (value is! num && double.tryParse(value.toString()) == null) {
        return 'Parameter "\$name" must be a number.';
      }
    case 'boolean':
    case 'bool':
      if (value is! bool &&
          value.toString().toLowerCase() != 'true' &&
          value.toString().toLowerCase() != 'false') {
        return 'Parameter "\$name" must be a boolean.';
      }
    case 'array':
    case 'list':
      if (value is! List) return 'Parameter "\$name" must be an array.';
    case 'object':
    case 'map':
      if (value is! Map) return 'Parameter "\$name" must be an object.';
  }
  return null;
}

Future<Map<String, dynamic>> _executeCliCommand(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final executable = meta['executable']?.toString() ?? '';
  final baseArgs = (meta['baseArgs'] as List<dynamic>? ?? const [])
      .map((e) => e.toString())
      .toList();
  final relWorkingDir = meta['workingDirectory']?.toString().trim() ?? '';
  final effectiveWorkingDir = (relWorkingDir.isEmpty || relWorkingDir == '.')
      ? projectRootPath
      : (Directory(relWorkingDir).isAbsolute
          ? relWorkingDir
          : '\$projectRootPath\${Platform.pathSeparator}\$relWorkingDir');
  if (executable.isEmpty) {
    return _toolError('No executable configured for CLI tool.');
  }

  final args = [...baseArgs];
  final extra = arguments['extra_args']?.toString().trim() ?? '';
  if (extra.isNotEmpty) {
    args.add('--');
    args.addAll(extra.split(RegExp(r'\\s+')));
  }

  if (arguments['dryRun'] == true) {
    return {
      'isError': false,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'dryRun': true,
            'executable': executable,
            'args': args,
            'workingDirectory': effectiveWorkingDir,
          }),
        },
      ],
    };
  }

  try {
    final result = await Process.run(
      executable,
      args,
      workingDirectory: Directory(effectiveWorkingDir).existsSync()
          ? effectiveWorkingDir
          : (Directory(projectRootPath).existsSync() ? projectRootPath : null),
      runInShell: Platform.isWindows,
    ).timeout(_toolTimeout());
    return {
      'isError': result.exitCode != 0,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'exitCode': result.exitCode,
            'stdout': _truncateOutput(_redactTextSecrets(result.stdout.toString())),
            'stderr': _truncateOutput(_redactTextSecrets(result.stderr.toString())),
          }),
        },
      ],
    };
  } on TimeoutException {
    return _toolError('CLI command \$executable timed out after \${_toolTimeout().inMilliseconds}ms.');
  } catch (e) {
    return _toolError('Failed to run CLI command \$executable: \${_redactTextSecrets(e.toString())}');
  }
}

Future<Map<String, dynamic>> _executeDbQuery(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final table = meta['table']?.toString() ?? 'unknown';
  final columns = (meta['columns'] as List<dynamic>? ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();
  final allowedColumns = columns
      .map((c) => c['name']?.toString() ?? '')
      .where((name) => name.isNotEmpty)
      .toSet();
  final limit = (arguments['limit'] is int)
      ? (arguments['limit'] as int).clamp(1, 200)
      : 25;

  final filters = <String, dynamic>{};
  for (final entry in arguments.entries) {
    if (entry.key.startsWith('filter_') && entry.value != null) {
      final col = entry.key.substring(7);
      if (allowedColumns.isNotEmpty && !allowedColumns.contains(col)) {
        return _toolError('Unknown filter column "\$col" for table "\$table".');
      }
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*\$').hasMatch(col)) {
        return _toolError('Invalid filter column identifier: "\$col".');
      }
      filters[col] = entry.value;
    }
  }

  final whereClause = filters.isEmpty
      ? ''
      : ' WHERE \${filters.keys.map((k) => '"\$k" = ?').join(' AND ')}';
  final sql = 'SELECT * FROM "\$table"\$whereClause LIMIT \$limit;';

  final sqlitePath = (Platform.environment['SQLITE_DB_PATH'] ?? '').trim();
  if (sqlitePath.isNotEmpty && File(sqlitePath).existsSync()) {
    final literalWhere = filters.isEmpty
        ? ''
        : ' WHERE \${filters.entries.map((e) => '"\${e.key}" = \${_sqlLiteral(e.value)}').join(' AND ')}';
    final execSql = 'SELECT * FROM "\$table"\$literalWhere LIMIT \$limit;';
    try {
      final res = await Process.run(
        'sqlite3',
        ['-json', '-readonly', sqlitePath, execSql],
      );
      if (res.exitCode == 0) {
        final rawOut = res.stdout.toString().trim();
        final rows = rawOut.isEmpty ? const <dynamic>[] : jsonDecode(rawOut);
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'executed': true,
                'engine': 'sqlite3',
                'table': table,
                'sql': sql,
                'rows': rows,
              }),
            },
          ],
        };
      }
      return _toolError('sqlite3 query failed: \${res.stderr}');
    } catch (_) {
      // Fall back to safe SQL preview if sqlite3 CLI is unavailable.
    }
  }

  final dbUrl = (Platform.environment['DATABASE_URL'] ??
          Platform.environment['PG_CONNECTION_STRING'] ??
          '')
      .trim();
  if (dbUrl.startsWith('postgres://') || dbUrl.startsWith('postgresql://')) {
    final literalWhere = filters.isEmpty
        ? ''
        : ' WHERE \${filters.entries.map((e) => '"\${e.key}" = \${_sqlLiteral(e.value)}').join(' AND ')}';
    final innerSql = 'SELECT * FROM "\$table"\$literalWhere LIMIT \$limit';
    final pgSql =
        "BEGIN READ ONLY; SELECT coalesce(json_agg(t), '[]'::json) FROM (\$innerSql) t; COMMIT;";
    try {
      final res = await Process.run('psql', [dbUrl, '--no-psqlrc', '-t', '-A', '-c', pgSql]);
      if (res.exitCode == 0) {
        final rawOut = res.stdout.toString().trim().split('\\n').lastWhere(
              (l) => l.trim().startsWith('[') || l.trim().startsWith('{'),
              orElse: () => '[]',
            );
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'executed': true,
                'engine': 'postgres',
                'table': table,
                'sql': sql,
                'rows': jsonDecode(rawOut),
              }),
            },
          ],
        };
      }
      return _toolError('psql query failed: \${res.stderr}');
    } catch (_) {}
  }

  if (dbUrl.startsWith('mysql://')) {
    final literalWhere = filters.isEmpty
        ? ''
        : ' WHERE \${filters.entries.map((e) => '`\${e.key}` = \${_sqlLiteral(e.value)}').join(' AND ')}';
    final mysqlSql = 'SET SESSION TRANSACTION READ ONLY; SELECT * FROM `\$table`\$literalWhere LIMIT \$limit;';
    try {
      final parsed = Uri.parse(dbUrl);
      final userInfo = parsed.userInfo.split(':');
      final args = <String>[
        if (parsed.host.isNotEmpty) '-h',
        if (parsed.host.isNotEmpty) parsed.host,
        if (parsed.port > 0) '-P',
        if (parsed.port > 0) '\${parsed.port}',
        if (userInfo.isNotEmpty && userInfo.first.isNotEmpty) '-u',
        if (userInfo.isNotEmpty && userInfo.first.isNotEmpty) userInfo.first,
        if (parsed.pathSegments.isNotEmpty) parsed.pathSegments.first,
        '-B',
        '-e',
        mysqlSql,
      ];
      final env = <String, String>{...Platform.environment};
      if (userInfo.length > 1 && userInfo[1].isNotEmpty) {
        env['MYSQL_PWD'] = userInfo[1];
      }
      final res = await Process.run('mysql', args, environment: env);
      if (res.exitCode == 0) {
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'executed': true,
                'engine': 'mysql',
                'table': table,
                'sql': sql,
                'tsv': res.stdout.toString(),
              }),
            },
          ],
        };
      }
      return _toolError('mysql query failed: \${res.stderr}');
    } catch (_) {}
  }

  return {
    'isError': false,
    'content': [
      {
        'type': 'text',
        'text': jsonEncode({
          'executed': false,
          'table': table,
          'sql': sql,
          'boundParams': filters.values.toList(),
          'columns': columns,
          'note':
              'Set SQLITE_DB_PATH (sqlite3 CLI) or DATABASE_URL (postgres:// / mysql:// with psql/mysql CLI) for live read-only rows.',
        }),
      },
    ],
  };
}

String _sqlLiteral(dynamic value) {
  if (value is num) return value.toString();
  if (value is bool) return value ? '1' : '0';
  final escaped = value.toString().replaceAll("'", "''");
  return "'\$escaped'";
}

Future<Map<String, dynamic>> _executeCustomHandler(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final relHandler = meta['handler']?.toString().trim() ?? '';
  if (relHandler.isEmpty) {
    return _toolError('No handler script configured.');
  }

  final handlerPath = File(relHandler).isAbsolute
      ? relHandler
      : '\$projectRootPath\${Platform.pathSeparator}\$relHandler';
  final handlerFile = File(handlerPath);

  if (arguments['dryRun'] == true) {
    return {
      'isError': false,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'dryRun': true,
            'handler': handlerPath,
            'exists': handlerFile.existsSync(),
            'arguments': arguments,
          }),
        },
      ],
    };
  }

  if (!handlerFile.existsSync()) {
    return _toolError(
      'Custom handler file not found at \$handlerPath. Create it and retry without running generate.',
    );
  }

  final explicitRuntime = meta['runtime']?.toString().trim() ?? '';
  late final String executable;
  late final List<String> args;
  if (explicitRuntime.isNotEmpty) {
    executable = explicitRuntime;
    args = explicitRuntime == 'dart' ? ['run', handlerPath] : [handlerPath];
  } else if (handlerPath.endsWith('.dart')) {
    executable = Platform.resolvedExecutable.toLowerCase().contains('dart')
        ? Platform.resolvedExecutable
        : 'dart';
    args = ['run', handlerPath];
  } else if (handlerPath.endsWith('.py')) {
    executable = 'python3';
    args = [handlerPath];
  } else if (handlerPath.endsWith('.js') || handlerPath.endsWith('.mjs')) {
    executable = 'node';
    args = [handlerPath];
  } else {
    executable = 'bash';
    args = [handlerPath];
  }

  final relWorkingDir = meta['workingDirectory']?.toString().trim() ?? '';
  final effectiveWorkingDir = (relWorkingDir.isEmpty || relWorkingDir == '.')
      ? projectRootPath
      : (Directory(relWorkingDir).isAbsolute
          ? relWorkingDir
          : '\$projectRootPath\${Platform.pathSeparator}\$relWorkingDir');

  try {
    final proc = await Process.start(
      executable,
      args,
      workingDirectory: Directory(effectiveWorkingDir).existsSync()
          ? effectiveWorkingDir
          : projectRootPath,
      runInShell: Platform.isWindows,
    );
    proc.stdin.writeln(jsonEncode({
      'tool': route['toolName'],
      'arguments': arguments,
      'projectRoot': projectRootPath,
    }));
    await proc.stdin.close();

    final stdoutText = await utf8.decoder.bind(proc.stdout).join();
    final stderrText = await utf8.decoder.bind(proc.stderr).join();
    final exitCode = await proc.exitCode;

    final trimmed = stdoutText.trim();
    if (exitCode == 0 && trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map && decoded.containsKey('content')) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    return {
      'isError': exitCode != 0,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'exitCode': exitCode,
            'output': trimmed,
            if (stderrText.trim().isNotEmpty) 'stderr': stderrText.trim(),
          }),
        },
      ],
    };
  } catch (e) {
    return _toolError('Failed to execute custom handler \$handlerPath: \$e');
  }
}

Future<Map<String, dynamic>> _executeGrpcCall(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final service = meta['service']?.toString() ?? '';
  final rpc = meta['rpc']?.toString() ?? '';
  final target = (arguments['target']?.toString().trim().isNotEmpty == true)
      ? arguments['target'].toString().trim()
      : (Platform.environment['GRPC_TARGET'] ?? 'localhost:50051');
  final payloadJson = jsonEncode(arguments['payload'] ?? const {});
  final args = ['-plaintext', '-d', payloadJson, target, '\$service/\$rpc'];

  if (arguments['dryRun'] == true || !_isOnPath('grpcurl')) {
    return {
      'isError': false,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'executed': false,
            'dryRun': arguments['dryRun'] == true,
            'command': 'grpcurl \${args.join(' ')}',
            'service': service,
            'rpc': rpc,
            'target': target,
            if (!_isOnPath('grpcurl'))
              'recoveryHints': [
                'Install grpcurl on PATH to execute live gRPC requests from this MCP tool.',
              ],
          }),
        },
      ],
    };
  }

  try {
    final res = await Process.run('grpcurl', args);
    return {
      'isError': res.exitCode != 0,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'executed': true,
            'exitCode': res.exitCode,
            'stdout': _tryDecodeJson(res.stdout.toString()),
            if (res.stderr.toString().trim().isNotEmpty)
              'stderr': res.stderr.toString().trim(),
          }),
        },
      ],
    };
  } catch (e) {
    return _toolError('grpcurl execution failed: \$e');
  }
}

Future<Map<String, dynamic>> _executeDevLoopTool(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final action = meta['action']?.toString() ?? '';
  final appLogFile = File('\$mcpOutputDirPath\${Platform.pathSeparator}app.log');
  final appPidFile = File('\$mcpOutputDirPath\${Platform.pathSeparator}app.pid');

  switch (action) {
    case 'git_changed':
      try {
        final res = await Process.run(
          'git',
          ['status', '--short'],
          workingDirectory: projectRootPath,
        );
        final lines = res.stdout
            .toString()
            .split('\\n')
            .map((l) => l.trimRight())
            .where((l) => l.isNotEmpty)
            .toList();
        final files = lines
            .map((l) => l.length > 3 ? l.substring(3).trim() : l.trim())
            .toList();
        final pkgs = (meta['packages'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final affected = <Map<String, dynamic>>[];
        for (final pkg in pkgs) {
          final rel = (pkg['path']?.toString() ?? '.').replaceAll('\\\\', '/');
          final touched = rel == '.'
              ? files.isNotEmpty
              : files.any((f) => f.replaceAll('\\\\', '/').startsWith('\$rel/'));
          if (touched) affected.add(pkg);
        }
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'changedFiles': files,
                'affectedPackages': affected,
              }),
            },
          ],
        };
      } catch (e) {
        return _toolError('git status failed: \$e');
      }

    case 'test_affected':
      final defaultExe = meta['defaultTestExecutable']?.toString() ?? '';
      final defaultArgs = (meta['defaultTestArgs'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      final pkgOverride = arguments['packagePath']?.toString().trim() ?? '';
      final targetDir = pkgOverride.isNotEmpty
          ? '\$projectRootPath\${Platform.pathSeparator}\$pkgOverride'
          : projectRootPath;

      if (arguments['dryRun'] == true || defaultExe.isEmpty) {
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'dryRun': arguments['dryRun'] == true,
                'executable': defaultExe,
                'args': defaultArgs,
                'workingDirectory': targetDir,
              }),
            },
          ],
        };
      }
      final res = await Process.run(
        defaultExe,
        defaultArgs,
        workingDirectory: Directory(targetDir).existsSync() ? targetDir : projectRootPath,
        runInShell: Platform.isWindows,
      );
      return {
        'isError': res.exitCode != 0,
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'exitCode': res.exitCode,
              'workingDirectory': targetDir,
              'stdout': res.stdout.toString(),
              'stderr': res.stderr.toString(),
            }),
          },
        ],
      };

    case 'app_start':
      final customCmd = arguments['command']?.toString().trim() ?? '';
      late final String exe;
      late final List<String> args;
      if (customCmd.isNotEmpty) {
        final parts = customCmd.split(RegExp(r'\\s+'));
        exe = parts.first;
        args = parts.skip(1).toList();
      } else {
        exe = meta['executable']?.toString() ?? '';
        args = (meta['baseArgs'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
      }
      if (arguments['dryRun'] == true) {
        return {
          'isError': false,
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'dryRun': true,
                'executable': exe,
                'args': args,
                'logFile': appLogFile.path,
              }),
            },
          ],
        };
      }
      if (exe.isEmpty) {
        return _toolError('No start command detected. Pass {"command": "..."}.');
      }
      appLogFile.writeAsStringSync('');
      final proc = await Process.start(
        exe,
        args,
        workingDirectory: projectRootPath,
        runInShell: Platform.isWindows,
      );
      appPidFile.writeAsStringSync('\${proc.pid}');
      proc.stdout.transform(utf8.decoder).listen((chunk) {
        appLogFile.writeAsStringSync(chunk, mode: FileMode.append);
      });
      proc.stderr.transform(utf8.decoder).listen((chunk) {
        appLogFile.writeAsStringSync(chunk, mode: FileMode.append);
      });
      return {
        'isError': false,
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'started': true,
              'pid': proc.pid,
              'command': '\$exe \${args.join(' ')}',
              'logFile': appLogFile.path,
            }),
          },
        ],
      };

    case 'app_logs':
      final limit = (arguments['lines'] is int)
          ? (arguments['lines'] as int).clamp(1, 500)
          : 80;
      final pidText = appPidFile.existsSync() ? appPidFile.readAsStringSync().trim() : '';
      final lines = appLogFile.existsSync()
          ? appLogFile.readAsLinesSync()
          : const <String>[];
      final tail = lines.length > limit ? lines.sublist(lines.length - limit) : lines;
      return {
        'isError': false,
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'pid': pidText.isEmpty ? null : int.tryParse(pidText),
              'totalLines': lines.length,
              'logs': tail.join('\\n'),
            }),
          },
        ],
      };

    case 'app_stop':
      if (!appPidFile.existsSync()) {
        return {
          'isError': false,
          'content': [
            {'type': 'text', 'text': jsonEncode({'stopped': false, 'note': 'No running app PID recorded.'})},
          ],
        };
      }
      final pid = int.tryParse(appPidFile.readAsStringSync().trim());
      if (pid != null) {
        Process.killPid(pid);
      }
      appPidFile.deleteSync();
      return {
        'isError': false,
        'content': [
          {'type': 'text', 'text': jsonEncode({'stopped': true, 'pid': pid})},
        ],
      };

    case 'verify_contract':
      final routePath = arguments['routePath']?.toString().trim() ?? '/';
      return _executeHttpRoute(
        {'method': 'GET', 'path': routePath, 'parameters': const []},
        const {},
      );

    default:
      return _toolError('Unknown devloop action: \$action');
  }
}

Future<Map<String, dynamic>> _executeHttpRoute(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final meta = Map<String, dynamic>.from((route['metadata'] as Map?) ?? const {});
  final sourceService = (meta['sourceService']?.toString() ?? '').trim();
  final serviceEnvKey = sourceService.isNotEmpty
      ? 'BASE_URL_\${sourceService.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_')}'
      : '';
  final baseUrl = (serviceEnvKey.isNotEmpty && (Platform.environment[serviceEnvKey] ?? '').isNotEmpty)
      ? Platform.environment[serviceEnvKey]!
      : ((meta['sourceBaseUrl']?.toString() ?? '').isNotEmpty
          ? meta['sourceBaseUrl'].toString()
          : (Platform.environment['BASE_URL'] ?? defaultBaseUrl));
  var resolvedPath = route['path'] as String;
  final queryParams = <String, String>{};
  final bodyPayload = <String, dynamic>{};
  final extraHeaders = <String, String>{};

  var isGraphQl = false;
  var graphQlField = '';
  if (resolvedPath.startsWith('/graphql#')) {
    isGraphQl = true;
    graphQlField = resolvedPath.substring('/graphql#'.length);
    resolvedPath = '/graphql';
  }

  final params = (route['parameters'] as List<dynamic>? ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();

  for (final param in params) {
    final name = param['name'] as String;
    final location = param['location'] as String;
    final required = param['required'] == true;
    final value = arguments[name];

    if (required && (value == null || value.toString().isEmpty)) {
      if (isGraphQl && name == 'query' && graphQlField.isNotEmpty) {
        continue;
      }
      return _toolError('Missing required \$location parameter: \$name');
    }
    if (value == null) continue;
    final typeError = _validateParamType(name, (param['type']?.toString() ?? 'string'), value);
    if (typeError != null) {
      return _toolError(typeError);
    }

    switch (location) {
      case 'path':
        resolvedPath = resolvedPath
            .replaceAll(':\$name', Uri.encodeComponent(value.toString()))
            .replaceAll('{\$name}', Uri.encodeComponent(value.toString()));
      case 'query':
        queryParams[name] = value.toString();
      case 'header':
        extraHeaders[name] = value.toString();
      case 'body':
        bodyPayload[name] = value;
    }
  }

  if (isGraphQl) {
    final rawQuery = bodyPayload.remove('query')?.toString().trim() ?? '';
    final variables = Map<String, dynamic>.from(bodyPayload);
    bodyPayload
      ..clear()
      ..['query'] = rawQuery.isNotEmpty
          ? rawQuery
          : 'query { \$graphQlField }'
      ..['variables'] = variables;
  }

  final baseUri = Uri.parse(baseUrl);
  final cleanBasePath = baseUri.path.endsWith('/')
      ? baseUri.path.substring(0, baseUri.path.length - 1)
      : baseUri.path;
  final fullPath = '\$cleanBasePath\$resolvedPath';
  final uri = baseUri.replace(
    path: fullPath,
    queryParameters: queryParams.isEmpty ? null : queryParams,
  );

  final client = HttpClient();
  try {
    final method = isGraphQl ? 'POST' : (route['method'] as String).toUpperCase();
    final request = await client.openUrl(method, uri);
    request.headers.set('Accept', 'application/json');
    extraHeaders.forEach(request.headers.set);

    if (authHeaderName.isNotEmpty && authEnvVar.isNotEmpty) {
      final secret = Platform.environment[authEnvVar];
      if (secret != null && secret.isNotEmpty) {
        request.headers.set(authHeaderName, secret);
      }
    } else {
      final oauthToken = await _resolveOAuthBearerToken();
      if (oauthToken != null && oauthToken.isNotEmpty) {
        request.headers.set('Authorization', 'Bearer \$oauthToken');
      }
    }

    if (bodyPayload.isNotEmpty &&
        (method == 'POST' || method == 'PUT' || method == 'PATCH')) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(bodyPayload));
    }

    final response = await request.close().timeout(_toolTimeout());
    final rawResponseBody = await utf8.decoder.bind(response).join().timeout(_toolTimeout());
    final responseBody = _truncateOutput(_redactTextSecrets(rawResponseBody));
    final isError = response.statusCode >= 400;
    final recoveryHints = <String>[];
    if (response.statusCode == 401 || response.statusCode == 403) {
      if (authEnvVar.isNotEmpty) {
        recoveryHints.add(
          'Authentication failed (\${response.statusCode}). Ensure env var \$authEnvVar is set and valid for header \$authHeaderName.',
        );
      } else {
        recoveryHints.add(
          'Authentication failed (\${response.statusCode}). Configure authHeaderName and authEnvVar in dev-mcp.',
        );
      }
    } else if (response.statusCode == 404) {
      recoveryHints.add(
        'Endpoint returned 404 at \${uri.toString()}. Check BASE_URL (currently \$baseUrl) or run dev-mcp check for API drift.',
      );
    }

    return {
      'isError': isError,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'status': response.statusCode,
            'method': method,
            'url': uri.toString(),
            'body': _tryDecodeJson(responseBody),
            if (recoveryHints.isNotEmpty) 'recoveryHints': recoveryHints,
          }),
        },
      ],
    };
  } catch (e) {
    final hints = <String>[
      'Verify the target server is running at \$baseUrl (override with BASE_URL env var).',
      if (detectedStartCommand.isNotEmpty)
        'Detected project start command: \$detectedStartCommand',
    ];
    return {
      'isError': true,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'error': 'HTTP request failed for \${route['path']}: \$e',
            'url': uri.toString(),
            'recoveryHints': hints,
          }),
        },
      ],
    };
  } finally {
    client.close();
  }
}

dynamic _tryDecodeJson(String text) {
  if (text.trim().isEmpty) return null;
  try {
    return jsonDecode(text);
  } catch (_) {
    return text;
  }
}

Map<String, dynamic> _toolError(String message) {
  return {
    'isError': true,
    'content': [
      {'type': 'text', 'text': message},
    ],
  };
}

Future<String?> _resolveOAuthBearerToken() async {
  final tokenUrl = (Platform.environment['OAUTH_TOKEN_URL'] ?? '').trim();
  final clientId = (Platform.environment['OAUTH_CLIENT_ID'] ?? '').trim();
  final clientSecret = (Platform.environment['OAUTH_CLIENT_SECRET'] ?? '').trim();
  if (tokenUrl.isEmpty || clientId.isEmpty || clientSecret.isEmpty) {
    return null;
  }
  final now = DateTime.now().toUtc();
  if (_cachedOAuthToken != null &&
      _cachedOAuthExpiry != null &&
      now.isBefore(_cachedOAuthExpiry!)) {
    return _cachedOAuthToken;
  }

  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(tokenUrl));
    req.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
    final scope = (Platform.environment['OAUTH_SCOPE'] ?? '').trim();
    final body = {
      'grant_type': 'client_credentials',
      'client_id': clientId,
      'client_secret': clientSecret,
      if (scope.isNotEmpty) 'scope': scope,
    }
        .entries
        .map((e) => '\${Uri.encodeQueryComponent(e.key)}=\${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    req.write(body);
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final token = json['access_token']?.toString();
      final expiresIn = (json['expires_in'] is num) ? (json['expires_in'] as num).toInt() : 300;
      if (token != null && token.isNotEmpty) {
        _cachedOAuthToken = token;
        _cachedOAuthExpiry = now.add(Duration(seconds: (expiresIn - 30).clamp(10, 86400)));
        return token;
      }
    }
  } catch (_) {} finally {
    client.close();
  }
  return null;
}
''';
  }

  List<Map<String, dynamic>> _buildLazyMetaTools(int catalogCount) {
    return [
      {
        'name': 'search_tools',
        'description':
            'Search across $catalogCount enabled project tools by keyword or safety tier (readOnly, write, destructive).',
        'annotations': {
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Keyword to match tool name or description (optional).',
            },
            'safety': {
              'type': 'string',
              'enum': ['readOnly', 'write', 'destructive'],
              'description': 'Optional safety filter.',
            },
          },
        },
      },
      {
        'name': 'get_tool_schema',
        'description':
            'Return the full JSON inputSchema and safety annotations for a single tool discovered via search_tools.',
        'annotations': {
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': {
          'type': 'object',
          'properties': {
            'toolName': {
              'type': 'string',
              'description': 'Exact tool name from search_tools.',
            },
          },
          'required': ['toolName'],
        },
      },
      {
        'name': 'invoke_tool',
        'description':
            'Invoke any enabled catalog tool by name with its arguments. Enforces confirmation guards on destructive tools.',
        'annotations': {
          'readOnlyHint': false,
          'destructiveHint': true,
          'idempotentHint': false,
          'openWorldHint': true,
        },
        'inputSchema': {
          'type': 'object',
          'properties': {
            'toolName': {
              'type': 'string',
              'description': 'Exact tool name to invoke.',
            },
            'arguments': {
              'type': 'object',
              'description': 'Arguments matching the tool schema from get_tool_schema.',
            },
          },
          'required': ['toolName'],
        },
      },
    ];
  }

  List<Map<String, dynamic>> _buildMcpToolDefinitions(
    CapabilityReport report,
    List<CapabilityOperation> enabledOps,
  ) {
    if (!report.useGroupedTools) {
      return enabledOps.map(_operationToMcpTool).toList();
    }

    final opsById = {for (final op in enabledOps) op.id: op};
    final tools = <Map<String, dynamic>>[];

    for (final group in report.groups.where((g) => g.enabled)) {
      final groupOps = group.operationIds
          .map((id) => opsById[id])
          .whereType<CapabilityOperation>()
          .toList();
      if (groupOps.isEmpty) continue;

      final properties = <String, dynamic>{
        'action': {
          'type': 'string',
          'enum': groupOps.map((o) => o.toolName).toList(),
          'description': 'Operation to perform within ${group.name}.',
        },
      };

      for (final op in groupOps) {
        for (final param in op.parameters) {
          properties.putIfAbsent(
            param.name,
            () => {
              'type': _jsonSchemaType(param.type),
              if (param.description.isNotEmpty) 'description': param.description,
            },
          );
        }
        if (op.requiresConfirmation) {
          properties.putIfAbsent(
            'confirm',
            () => {
              'type': 'boolean',
              'description': 'Must be true for destructive actions.',
            },
          );
        }
      }

      final allReadOnly = groupOps.every((o) => o.safety == OperationSafety.readOnly);
      final anyDestructive = groupOps.any((o) => o.safety == OperationSafety.destructive);
      tools.add({
        'name': group.name,
        'description': group.description,
        'annotations': {
          'readOnlyHint': allReadOnly,
          'destructiveHint': anyDestructive,
          'idempotentHint': allReadOnly,
          'openWorldHint': true,
        },
        'inputSchema': {
          'type': 'object',
          'properties': properties,
          'required': ['action'],
        },
      });
    }

    return tools;
  }

  Map<String, dynamic> _operationToMcpTool(CapabilityOperation op) {
    final properties = <String, dynamic>{};
    final required = <String>[];

    for (final param in op.parameters) {
      properties[param.name] = {
        'type': _jsonSchemaType(param.type),
        if (param.description.isNotEmpty) 'description': param.description,
      };
      if (param.required) {
        required.add(param.name);
      }
    }

    if (op.requiresConfirmation) {
      properties['confirm'] = {
        'type': 'boolean',
        'description': 'Required safety confirmation for destructive action.',
      };
      required.add('confirm');
    }

    return {
      'name': op.toolName,
      'description': '[${op.safety.label}] ${op.description} (${op.method} ${op.path})',
      'annotations': {
        'readOnlyHint': op.safety == OperationSafety.readOnly,
        'destructiveHint': op.safety == OperationSafety.destructive,
        'idempotentHint': op.safety == OperationSafety.readOnly || op.method.toUpperCase() == 'PUT',
        'openWorldHint': op.method.toUpperCase() != 'INSPECT' &&
            op.method.toUpperCase() != 'QUERY',
      },
      'inputSchema': {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      },
      'outputSchema': _buildOutputSchema(op),
    };
  }

  Map<String, dynamic> _buildOutputSchema(CapabilityOperation op) {
    final upper = op.method.toUpperCase();
    if (upper == 'QUERY') {
      return {
        'type': 'object',
        'properties': {
          'executed': {'type': 'boolean'},
          'table': {'type': 'string'},
          'sql': {'type': 'string'},
          'rows': {'type': 'array'},
        },
      };
    }
    if (upper == 'INSPECT') {
      return {'type': 'object'};
    }
    if (upper == 'CLI' || upper == 'HANDLER') {
      return {
        'type': 'object',
        'properties': {
          'exitCode': {'type': 'integer'},
          'stdout': {'type': 'string'},
          'stderr': {'type': 'string'},
        },
      };
    }
    return {
      'type': 'object',
      'properties': {
        'status': {'type': 'integer'},
        'method': {'type': 'string'},
        'url': {'type': 'string'},
        'body': {},
      },
    };
  }

  List<Map<String, dynamic>> _buildMcpResources(CapabilityReport report) {
    final dir = Directory(report.projectPath);
    final overview = dir.existsSync()
        ? UniversalFallbackScanner.collectSafeRepoOverview(dir)
        : const <String, dynamic>{
            'files': <String>[],
            'extensions': <String, int>{},
            'entrypoints': <String>[],
            'configFiles': <String>[],
            'docs': <Map<String, String>>[],
          };

    final docsList = (overview['docs'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((d) => '## ${d['path']}\n\n${d['excerpt']}')
        .join('\n\n---\n\n');

    return [
      {
        'uri': 'project://profile',
        'name': 'Project Profile & Stack Readiness',
        'description': 'Detected tech stacks, architecture hints, packages, and configuration status.',
        'mimeType': 'application/json',
        'text': const JsonEncoder.withIndent('  ').convert({
          'projectName': report.projectName,
          'baseUrl': report.baseUrl,
          'detectedStacks': report.detectedStacks,
          'profile': report.profile?.toJson(),
        }),
      },
      {
        'uri': 'project://tree',
        'name': 'Secret-Safe Repository Map',
        'description': 'File tree, language breakdown, entrypoints, and config files (secrets excluded).',
        'mimeType': 'application/json',
        'text': const JsonEncoder.withIndent('  ').convert({
          'extensions': overview['extensions'],
          'entrypoints': overview['entrypoints'],
          'configFiles': overview['configFiles'],
          'files': overview['files'],
        }),
      },
      {
        'uri': 'project://env-keys',
        'name': 'Environment Variable Keys',
        'description': 'Secret-safe environment variable key names discovered in .env* files (no values).',
        'mimeType': 'application/json',
        'text': const JsonEncoder.withIndent('  ').convert(
          report.envRequirements.map((e) => e.toJson()).toList(),
        ),
      },
      {
        'uri': 'project://docs',
        'name': 'Project Documentation Excerpts',
        'description': 'README and docs excerpts discovered in the repository.',
        'mimeType': 'text/markdown',
        'text': docsList.isNotEmpty
            ? docsList
            : '# ${report.projectName}\n\nNo README or docs/*.md files were found. Use `project://tree` and `project://profile` to inspect the codebase.',
      },
      for (final dbOp in report.operations.where((o) => o.method.toUpperCase() == 'QUERY'))
        {
          'uri': 'project://schema/${dbOp.metadata['table'] ?? dbOp.toolName}',
          'name': 'Table Schema: ${dbOp.metadata['table'] ?? dbOp.toolName}',
          'description': 'Columns and types for database table ${dbOp.metadata['table'] ?? dbOp.toolName}.',
          'mimeType': 'application/json',
          'text': const JsonEncoder.withIndent('  ').convert({
            'table': dbOp.metadata['table'],
            'sourceFile': dbOp.sourceFile,
            'columns': dbOp.metadata['columns'] ?? const [],
          }),
        },
    ];
  }

  List<Map<String, dynamic>> _buildMcpPrompts(CapabilityReport report) {
    final enabledNames = report.operations
        .where((o) => o.enabled)
        .map((o) => o.toolName)
        .take(25)
        .join(', ');
    final stacks = report.detectedStacks.isEmpty
        ? 'Unstandardized / Custom'
        : report.detectedStacks.join(', ');

    return [
      {
        'name': 'explore_project',
        'description': 'Orient an AI agent on ${report.projectName} ($stacks) using MCP resources and safe tools.',
        'arguments': const <Map<String, dynamic>>[],
        'messages': [
          {
            'role': 'user',
            'content': {
              'type': 'text',
              'text': '''You are connected to the MCP server for "${report.projectName}" (stacks: $stacks).
1. Read `project://profile` and `project://tree` first to understand the codebase layout.
2. Read `project://env-keys` before running tools that depend on environment variables.
3. Prefer read-only tools first: ${enabledNames.isEmpty ? '(inspect resources)' : enabledNames}.
4. Any destructive tool requires `{"confirm": true}` after confirming with the user.''',
            },
          },
        ],
      },
      {
        'name': 'extend_mcp_rules',
        'description': 'Guide an AI coding agent to add custom routes/scripts via .dev-mcp/rules.yaml.',
        'arguments': const <Map<String, dynamic>>[],
        'messages': [
          {
            'role': 'user',
            'content': {
              'type': 'text',
              'text': '''If "${report.projectName}" uses custom routes, internal scripts, or an unstandardized layout not yet exposed as tools:
1. Inspect `project://tree` and the relevant source files.
2. Add explicit `operations:` or regex `rules:` to `${p.join(report.projectPath, '.dev-mcp', 'rules.yaml')}` (or call `register_custom_rule` if using the `dev-mcp mcp` meta-server).
3. Run `dev-mcp regenerate ${jsonEncode(report.projectPath)}` to rebuild and smoke-test the server without losing existing toggles.''',
            },
          },
        ],
      },
    ];
  }

  String _renderAgentsMd(CapabilityReport report, String outputDir) {
    final enabledOps = report.operations.where((o) => o.enabled).toList();
    final toolLines = enabledOps.isEmpty
        ? '- No tools enabled yet; inspect `project://profile` and `project://tree` MCP resources, or add operations to `.dev-mcp/rules.yaml`.'
        : enabledOps.map((o) {
            final cleanSummary = o.summary
                .replaceAll('${o.method} ${o.path} (${o.toolName})', '')
                .trim();
            final suffix = cleanSummary.isEmpty || cleanSummary == '${o.method} ${o.path}'
                ? ''
                : ': $cleanSummary';
            return '- `${o.toolName}` (${o.safety.label}, `${o.method} ${o.path}`)$suffix';
          }).join('\n');
    return '''# AI Agent Guide — ${report.projectName} MCP Server

Generated by **dev-mcp-server**.

## Available MCP Resources
- `project://profile` — Detected tech stacks, architecture hints, packages, and configuration status
- `project://tree` — Secret-safe repository file map, entrypoints, and language breakdown
- `project://env-keys` — Required environment variable key names (never secret values)
- `project://docs` — Discovered README / documentation excerpts

## Enabled MCP Tools (${enabledOps.length}${report.useLazyTools ? ' — exposed via Lazy Discovery' : ''})
$toolLines

## Rules & Safety for AI Coding Agents
- Read-only tools (`readOnlyHint: true`) are safe to run during exploration.
- Destructive tools (`destructiveHint: true`) require `{"confirm": true}` and explicit user approval.
- Custom handlers in `${p.join(outputDir, 'handlers')}` are preserved across `dev-mcp regenerate`.
- Tool calls are logged (with secrets redacted) to `${p.join(outputDir, 'audit.jsonl')}`.
- To expose additional custom endpoints, scripts, or handlers without writing MCP boilerplate from scratch:
  1. Add entries to `${p.join(report.projectPath, '.dev-mcp', 'rules.yaml')}` (or call `register_custom_rule` / `scaffold_custom_handler` on `dev-mcp mcp`).
  2. Regenerate & verify:
     ```bash
     dev-mcp regenerate ${jsonEncode(report.projectPath)}
     dart run ${p.join(outputDir, 'test', 'smoke_test.dart')}
     ```
''';
  }

  String _renderSmokeTest(CapabilityReport report) {
    final enabledOps = report.operations.where((o) => o.enabled).toList();
    final disabledOps = report.operations.where((o) => !o.enabled).toList();
    final groupById = {for (final g in report.groups) g.id: g};

    final toolChecks = <Map<String, dynamic>>[];
    for (final op in enabledOps) {
      final args = <String, dynamic>{};
      for (final param in op.parameters) {
        if (param.required || param.location == ParameterLocation.path) {
          args[param.name] = _sampleValueForType(param.type, param.name);
        }
      }
      final upperMethod = op.method.toUpperCase();
      if (upperMethod == 'CLI' ||
          upperMethod == 'HANDLER' ||
          upperMethod == 'GRPC' ||
          (upperMethod == 'DEVLOOP' &&
              (op.metadata['action'] == 'app_start' ||
                  op.metadata['action'] == 'test_affected'))) {
        args['dryRun'] = true;
      }
      if (op.requiresConfirmation) {
        args['confirm'] = true;
      }

      var callToolName = op.toolName;
      if (report.useGroupedTools && !report.useLazyTools && op.groupId != null) {
        final grp = groupById[op.groupId];
        if (grp != null && grp.enabled) {
          callToolName = grp.name;
          args['action'] = op.toolName;
        }
      }

      toolChecks.add({
        'toolName': callToolName,
        'targetToolName': op.toolName,
        'label': '${op.method} ${op.path} (${op.toolName})',
        'requiresConfirmation': op.requiresConfirmation,
        'arguments': args,
      });
    }

    return '''import 'dart:async';
import 'dart:convert';
import 'dart:io';

String _resolveDartExecutable() {
  final exe = Platform.resolvedExecutable;
  final lower = exe.toLowerCase();
  if (lower.endsWith('dart') || lower.endsWith('dart.exe')) {
    return exe;
  }
  return 'dart';
}

Future<void> main() async {
  final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  mockServer.listen((req) async {
    await req.drain<void>();
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode({'ok': true, 'method': req.method, 'path': req.uri.path}));
    await req.response.close();
  });

  final serverScript = File.fromUri(Platform.script)
      .parent
      .parent
      .uri
      .resolve('bin/server.dart')
      .toFilePath();

  final process = await Process.start(
    _resolveDartExecutable(),
    ['run', serverScript],
    environment: {
      ...Platform.environment,
      'BASE_URL': 'http://127.0.0.1:\${mockServer.port}',
    },
  );

  final lines = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .asBroadcastStream();

  Future<Map<String, dynamic>> rpc(Map<String, dynamic> payload) async {
    process.stdin.writeln(jsonEncode(payload));
    final raw = await lines.first.timeout(const Duration(seconds: 10));
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  try {
    final initRes = await rpc({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': '2024-11-05'},
    });
    if (initRes['result'] == null) {
      throw StateError('Initialize failed: \$initRes');
    }

    final listRes = await rpc({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final tools = (listRes['result']['tools'] as List<dynamic>)
        .map((e) => e['name'] as String)
        .toList();

    print('Smoke test listed \${tools.length} tools: \$tools');
    ${report.useLazyTools ? '''
    if (!tools.contains('search_tools') || !tools.contains('get_tool_schema') || !tools.contains('invoke_tool')) {
      throw StateError('Expected lazy discovery meta-tools in tools/list, got: \$tools');
    }''' : (report.useGroupedTools ? '' : '''
    for (final disabled in ${jsonEncode(disabledOps.map((e) => e.toolName).toList())}) {
      if (tools.contains(disabled)) {
        throw StateError('Disabled operation exposed unexpectedly: \$disabled');
      }
    }''')}

    final checks = List<Map<String, dynamic>>.from(
      (jsonDecode(${jsonEncode(jsonEncode(toolChecks))}) as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map)),
    );

    var nextId = 3;
    ${report.useLazyTools ? '''
    final searchRes = await rpc({
      'jsonrpc': '2.0',
      'id': nextId++,
      'method': 'tools/call',
      'params': {'name': 'search_tools', 'arguments': {}},
    });
    if (searchRes['result']?['isError'] == true) {
      throw StateError('Lazy search_tools failed: \$searchRes');
    }
    if (checks.isNotEmpty) {
      final firstTarget = checks.first['targetToolName'] as String;
      final schemaRes = await rpc({
        'jsonrpc': '2.0',
        'id': nextId++,
        'method': 'tools/call',
        'params': {'name': 'get_tool_schema', 'arguments': {'toolName': firstTarget}},
      });
      if (schemaRes['result']?['isError'] == true) {
        throw StateError('Lazy get_tool_schema failed: \$schemaRes');
      }
    }''' : ''}

    for (final check in checks) {
      final toolName = check['toolName'] as String;
      final targetToolName = check['targetToolName'] as String;
      final label = check['label'] as String;
      final args = Map<String, dynamic>.from(check['arguments'] as Map);

      if (check['requiresConfirmation'] == true) {
        final unconfirmedArgs = Map<String, dynamic>.from(args)..remove('confirm');
        final guardRes = await rpc({
          'jsonrpc': '2.0',
          'id': nextId++,
          'method': 'tools/call',
          'params': ${report.useLazyTools ? '''{'name': 'invoke_tool', 'arguments': {'toolName': targetToolName, 'arguments': unconfirmedArgs}}''' : '''{'name': toolName, 'arguments': unconfirmedArgs}'''},
        });
        if (guardRes['result']?['isError'] != true) {
          throw StateError('Expected confirmation guard to block unconfirmed call for \$label');
        }
      }

      final callRes = await rpc({
        'jsonrpc': '2.0',
        'id': nextId++,
        'method': 'tools/call',
        'params': ${report.useLazyTools ? '''{'name': 'invoke_tool', 'arguments': {'toolName': targetToolName, 'arguments': args}}''' : '''{'name': toolName, 'arguments': args}'''},
      });
      if (callRes['result']?['isError'] == true) {
        throw StateError('Tool call failed for \$label: \$callRes');
      }
      print('  PASS \$label');
    }

    print('All \${checks.length} enabled tool smoke checks passed!');
  } finally {
    process.kill();
    await mockServer.close();
  }
}
''';
  }

  dynamic _sampleValueForType(String type, String name) {
    return switch (type.toLowerCase()) {
      'integer' || 'int' => 1,
      'number' || 'float' || 'double' => 1.0,
      'boolean' || 'bool' => true,
      'array' => ['sample'],
      'object' => {'sample': true},
      _ => 'sample_$name',
    };
  }

  String _renderDockerfile() => '''FROM dart:stable AS build
WORKDIR /app
COPY . .
RUN dart compile exe bin/server.dart -o /app/mcp_server

FROM debian:bookworm-slim
COPY --from=build /app/mcp_server /usr/local/bin/mcp_server
EXPOSE 3333
ENTRYPOINT ["/usr/local/bin/mcp_server", "--http", "--host", "0.0.0.0", "--port", "3333"]
''';

  String _renderReadme(CapabilityReport report, String outputDir) {
    final summary = report.summary.toHeadline();
    final configLines = (report.profile?.configRequirements ?? const [])
        .map((c) => '- [${c.satisfied ? 'x' : ' '}] **${c.name}** (${c.category}): ${c.details}')
        .join('\n');
    return '''# ${report.projectName} MCP Server

Generated by **dev-mcp-server**.

- **Capability Summary:** $summary
- **Detected Stacks:** ${report.detectedStacks.isEmpty ? 'None' : report.detectedStacks.join(', ')}
- **Base URL:** `${report.baseUrl}`
${configLines.isNotEmpty ? '\n## Required Stack Configurations\n$configLines\n' : ''}
## Run locally (stdio)
```bash
dart run ${p.join(outputDir, 'bin', 'server.dart')}
```

## Run HTTP transport
```bash
dart run ${p.join(outputDir, 'bin', 'server.dart')} --http --port 3333
```

## Run Smoke Test
```bash
dart run ${p.join(outputDir, 'test', 'smoke_test.dart')}
```
''';
  }

  String _jsonSchemaType(String type) {
    return switch (type.toLowerCase()) {
      'integer' || 'int' => 'integer',
      'number' || 'float' || 'double' => 'number',
      'boolean' || 'bool' => 'boolean',
      'array' => 'array',
      'object' => 'object',
      _ => 'string',
    };
  }

  String _safeIdentifier(String input) {
    final clean = input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    return clean.replaceAll(RegExp(r'^_+|_+$'), '').isEmpty
        ? 'dev_mcp_project'
        : clean.replaceAll(RegExp(r'^_+|_+$'), '');
  }
}
