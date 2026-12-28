import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'mcp_bridge.dart';

/// Describes a single child repository mounted into [WorkspaceGateway].
class GatewayRepoEntry {
  const GatewayRepoEntry({
    required this.alias,
    required this.projectPath,
    this.baseUrl,
  });

  final String alias;
  final String projectPath;
  final String? baseUrl;
}

/// Aggregates multiple repositories' generated MCP servers behind one unified
/// MCP server (`stdio` or `--http`), namespacing tools as `<alias>__<toolName>`.
class WorkspaceGateway {
  WorkspaceGateway({
    ProjectScanner? scanner,
    McpServerGenerator? generator,
  })  : _scanner = scanner ?? ProjectScanner(),
        _generator = generator ?? McpServerGenerator();

  final ProjectScanner _scanner;
  final McpServerGenerator _generator;

  final Map<String, McpBridge> _bridges = {};
  final List<Map<String, dynamic>> _aggregatedTools = [];
  final Map<String, String> _toolToAlias = {};
  final Map<String, String> _toolToOriginalName = {};
  final List<Map<String, dynamic>> _aggregatedResources = [];
  final Map<String, String> _resourceToAlias = {};

  /// Parses `.dev-mcp/gateway.yaml` (list of `repos: [{alias, path, baseUrl}]`).
  static List<GatewayRepoEntry> loadConfig(File configFile) {
    final decoded = loadYaml(configFile.readAsStringSync());
    if (decoded is! YamlMap || decoded['repos'] is! YamlList) {
      throw ArgumentError('Invalid gateway config in ${configFile.path}: expected `repos:` list.');
    }
    final entries = <GatewayRepoEntry>[];
    for (final item in decoded['repos'] as YamlList) {
      if (item is! YamlMap) continue;
      final rawPath = item['path']?.toString().trim() ?? '';
      if (rawPath.isEmpty) continue;
      final abs = p.isAbsolute(rawPath)
          ? p.normalize(rawPath)
          : p.normalize(p.join(configFile.parent.parent.path, rawPath));
      final alias = toSnakeCase(
        item['alias']?.toString().trim().isNotEmpty == true
            ? item['alias'].toString().trim()
            : p.basename(abs),
      );
      entries.add(
        GatewayRepoEntry(
          alias: alias,
          projectPath: abs,
          baseUrl: item['baseUrl']?.toString().trim(),
        ),
      );
    }
    return entries;
  }

  /// Starts child MCP bridges for all [repos] (auto-generating `.dev-mcp/` if missing).
  Future<void> start(
    List<GatewayRepoEntry> repos, {
    bool autoGenerate = true,
  }) async {
    await stop();

    for (final repo in repos) {
      final absPath = p.normalize(p.absolute(repo.projectPath));
      final mcpDir = p.join(absPath, '.dev-mcp');
      var serverFile = File(p.join(mcpDir, 'bin', 'server.dart'));
      String baseUrl = repo.baseUrl ?? 'http://localhost:3000';

      if (!serverFile.existsSync() && autoGenerate) {
        final report = _scanner.scan(absPath);
        baseUrl = repo.baseUrl ?? report.baseUrl;
        final artifacts = _generator.generate(report, outputDir: mcpDir);
        serverFile = File(artifacts.serverFile);
      } else if (repo.baseUrl == null) {
        final reportFile = File(p.join(mcpDir, 'capability-report.json'));
        if (reportFile.existsSync()) {
          try {
            final rep = CapabilityReport.fromJson(
              jsonDecode(reportFile.readAsStringSync()) as Map<String, dynamic>,
            );
            baseUrl = rep.baseUrl;
          } catch (_) {}
        }
      }

      if (!serverFile.existsSync()) {
        throw StateError(
          'No generated MCP server at ${serverFile.path} for repo "${repo.alias}". Run `dev-mcp generate` or pass --auto-generate.',
        );
      }

      final bridge = McpBridge();
      await bridge.start(serverFile: serverFile.path, baseUrl: baseUrl);
      _bridges[repo.alias] = bridge;

      final tools = await bridge.listTools();
      for (final tool in tools) {
        final origName = tool['name']?.toString() ?? '';
        if (origName.isEmpty) continue;
        final namespaced = '${repo.alias}__$origName';
        _toolToAlias[namespaced] = repo.alias;
        _toolToOriginalName[namespaced] = origName;
        _aggregatedTools.add({
          ...tool,
          'name': namespaced,
          'description': '[${repo.alias}] ${tool['description'] ?? ''}',
        });
      }

      try {
        final resResp = await bridge.sendRpc('resources/list', const {});
        final resources =
            (resResp['result']?['resources'] as List<dynamic>? ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
        for (final r in resources) {
          final uri = r['uri']?.toString() ?? '';
          if (uri.isEmpty) continue;
          final nsUri = 'gateway://${repo.alias}/${uri.replaceAll('://', '/')}';
          _resourceToAlias[nsUri] = '${repo.alias}|$uri';
          _aggregatedResources.add({
            ...r,
            'uri': nsUri,
            'name': '[${repo.alias}] ${r['name'] ?? uri}',
          });
        }
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    for (final b in _bridges.values) {
      await b.stop();
    }
    _bridges.clear();
    _aggregatedTools.clear();
    _toolToAlias.clear();
    _toolToOriginalName.clear();
    _aggregatedResources.clear();
    _resourceToAlias.clear();
  }

  Future<Map<String, dynamic>?> handleJsonRpc(
    Map<String, dynamic> request,
  ) async {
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
              'resources': {'subscribe': false, 'listChanged': false},
            },
            'serverInfo': {'name': 'dev-mcp-gateway', 'version': '0.1.0'},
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
          'result': {'tools': _aggregatedTools},
        };
      case 'tools/call':
        final name = params['name']?.toString() ?? '';
        final args =
            Map<String, dynamic>.from((params['arguments'] as Map?) ?? const {});
        final alias = _toolToAlias[name];
        final orig = _toolToOriginalName[name];
        if (alias == null || orig == null || !_bridges.containsKey(alias)) {
          return {
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'isError': true,
              'content': [
                {'type': 'text', 'text': 'Unknown gateway tool: $name'},
              ],
            },
          };
        }
        final childResp = await _bridges[alias]!.sendRpc('tools/call', {
          'name': orig,
          'arguments': args,
        });
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': childResp['result'] ?? childResp,
        };
      case 'resources/list':
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': {'resources': _aggregatedResources},
        };
      case 'resources/read':
        final uri = params['uri']?.toString() ?? '';
        final mapping = _resourceToAlias[uri];
        if (mapping == null) {
          return {
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32602, 'message': 'Resource not found: $uri'},
          };
        }
        final parts = mapping.split('|');
        final alias = parts[0];
        final origUri = parts.sublist(1).join('|');
        final childResp = await _bridges[alias]!.sendRpc('resources/read', {
          'uri': origUri,
        });
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': childResp['result'] ?? childResp,
        };
      default:
        return {
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32601, 'message': 'Method not found: $method'},
        };
    }
  }

  Future<void> serveStdio() async {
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
          'error': {'code': -32700, 'message': 'Parse error: $e'},
        }));
      }
    }
  }
}
