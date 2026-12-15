import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';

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
    final toolsPayload = _buildMcpToolDefinitions(report, enabledOps);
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
    final encodedRoutes = jsonEncode(routesPayload);
    final encodedGroups = jsonEncode(groupsPayload);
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
const bool useGroupedTools = ${report.useGroupedTools};
const String authHeaderName = ${jsonEncode(report.authHeaderName)};
const String authEnvVar = ${jsonEncode(report.authEnvVar)};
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

final List<Map<String, dynamic>> enabledRoutes = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedRoutes)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

final List<Map<String, dynamic>> enabledGroups = List<Map<String, dynamic>>.from(
  (jsonDecode(${jsonEncode(encodedGroups)}) as List<dynamic>)
      .map((e) => Map<String, dynamic>.from(e as Map)),
);

Future<void> main(List<String> args) async {
  _logPreflightWarnings();
  final httpPortIndex = args.indexOf('--port');
  final isHttp = args.contains('--http') || httpPortIndex != -1;
  final port = httpPortIndex != -1 && httpPortIndex + 1 < args.length
      ? int.tryParse(args[httpPortIndex + 1]) ?? 3333
      : 3333;

  if (isHttp) {
    await _runHttpServer(port);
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

Future<void> _runHttpServer(int port) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  stderr.writeln('\$serverName listening on http://127.0.0.1:\$port/mcp');
  await for (final req in server) {
    req.response.headers.set('Access-Control-Allow-Origin', '*');
    req.response.headers.set('Access-Control-Allow-Headers', 'Content-Type');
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
        ...preflight,
      }));
      await req.response.close();
      continue;
    }
    if (req.uri.path == '/mcp' && req.method == 'POST') {
      final body = await utf8.decoder.bind(req).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final rpc = await handleJsonRpc(decoded);
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(rpc ?? {'ok': true}));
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
            'tools': {'listChanged': false},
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
  Map<String, dynamic>? targetRoute;

  if (useGroupedTools) {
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

  if (targetRoute['requiresConfirmation'] == true &&
      arguments['confirm'] != true) {
    return _toolError(
      'Confirmation required: "\${targetRoute['toolName']}" is flagged as destructive. Pass {"confirm": true} to execute.',
    );
  }

  final routeMethod = (targetRoute['method'] as String).toUpperCase();
  if (routeMethod == 'INSPECT') {
    return _executeInspectTool(targetRoute);
  }
  if (routeMethod == 'CLI') {
    return _executeCliCommand(targetRoute, arguments);
  }
  if (routeMethod == 'QUERY') {
    return _executeDbQuery(targetRoute, arguments);
  }
  return _executeHttpRoute(targetRoute, arguments);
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
    );
    return {
      'isError': result.exitCode != 0,
      'content': [
        {
          'type': 'text',
          'text': jsonEncode({
            'exitCode': result.exitCode,
            'stdout': result.stdout.toString(),
            'stderr': result.stderr.toString(),
          }),
        },
      ],
    };
  } catch (e) {
    return _toolError('Failed to run CLI command \$executable: \$e');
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
          'note': 'Set SQLITE_DB_PATH (with sqlite3 CLI) to execute live read-only rows.',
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

Future<Map<String, dynamic>> _executeHttpRoute(
  Map<String, dynamic> route,
  Map<String, dynamic> arguments,
) async {
  final baseUrl = Platform.environment['BASE_URL'] ?? defaultBaseUrl;
  var resolvedPath = route['path'] as String;
  final queryParams = <String, String>{};
  final bodyPayload = <String, dynamic>{};
  final extraHeaders = <String, String>{};

  final params = (route['parameters'] as List<dynamic>? ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();

  for (final param in params) {
    final name = param['name'] as String;
    final location = param['location'] as String;
    final required = param['required'] == true;
    final value = arguments[name];

    if (required && (value == null || value.toString().isEmpty)) {
      return _toolError('Missing required \$location parameter: \$name');
    }
    if (value == null) continue;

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
    final method = (route['method'] as String).toUpperCase();
    final request = await client.openUrl(method, uri);
    request.headers.set('Accept', 'application/json');
    extraHeaders.forEach(request.headers.set);

    if (authHeaderName.isNotEmpty && authEnvVar.isNotEmpty) {
      final secret = Platform.environment[authEnvVar];
      if (secret != null && secret.isNotEmpty) {
        request.headers.set(authHeaderName, secret);
      }
    }

    if (bodyPayload.isNotEmpty &&
        (method == 'POST' || method == 'PUT' || method == 'PATCH')) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(bodyPayload));
    }

    final response = await request.close();
    final responseBody = await utf8.decoder.bind(response).join();
    final isError = response.statusCode >= 400;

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
          }),
        },
      ],
    };
  } catch (e) {
    return _toolError('HTTP request failed for \${route['path']}: \$e');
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
''';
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

      tools.add({
        'name': group.name,
        'description': group.description,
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
      'inputSchema': {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      },
    };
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
      if (op.method == 'CLI') {
        args['dryRun'] = true;
      }
      if (op.requiresConfirmation) {
        args['confirm'] = true;
      }

      var callToolName = op.toolName;
      if (report.useGroupedTools && op.groupId != null) {
        final grp = groupById[op.groupId];
        if (grp != null && grp.enabled) {
          callToolName = grp.name;
          args['action'] = op.toolName;
        }
      }

      toolChecks.add({
        'toolName': callToolName,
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
    ${report.useGroupedTools ? '' : '''
    for (final disabled in ${jsonEncode(disabledOps.map((e) => e.toolName).toList())}) {
      if (tools.contains(disabled)) {
        throw StateError('Disabled operation exposed unexpectedly: \$disabled');
      }
    }'''}

    final checks = List<Map<String, dynamic>>.from(
      (jsonDecode(${jsonEncode(jsonEncode(toolChecks))}) as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map)),
    );

    var nextId = 3;
    for (final check in checks) {
      final toolName = check['toolName'] as String;
      final label = check['label'] as String;
      final args = Map<String, dynamic>.from(check['arguments'] as Map);

      if (check['requiresConfirmation'] == true) {
        final unconfirmedArgs = Map<String, dynamic>.from(args)..remove('confirm');
        final guardRes = await rpc({
          'jsonrpc': '2.0',
          'id': nextId++,
          'method': 'tools/call',
          'params': {'name': toolName, 'arguments': unconfirmedArgs},
        });
        if (guardRes['result']?['isError'] != true) {
          throw StateError('Expected confirmation guard to block unconfirmed call for \$label');
        }
      }

      final callRes = await rpc({
        'jsonrpc': '2.0',
        'id': nextId++,
        'method': 'tools/call',
        'params': {'name': toolName, 'arguments': args},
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
ENTRYPOINT ["/usr/local/bin/mcp_server", "--http", "--port", "3333"]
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
