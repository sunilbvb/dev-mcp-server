import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;

/// Result of linking or unlinking an MCP server into an IDE/client config file.
class IdeLinkResult {
  const IdeLinkResult({
    required this.client,
    required this.configPath,
    required this.serverKey,
    required this.action,
    this.backupPath,
    this.dryRun = false,
  });

  final String client;
  final String configPath;
  final String serverKey;
  final String action;
  final String? backupPath;
  final bool dryRun;

  Map<String, dynamic> toJson() => {
        'client': client,
        'configPath': configPath,
        'serverKey': serverKey,
        'action': action,
        if (backupPath != null) 'backupPath': backupPath,
        'dryRun': dryRun,
      };
}

/// Safely merges or removes MCP server entries in Cursor, VS Code, Claude Desktop,
/// and Antigravity configuration files (with automatic `.bak` backups).
class IdeLinker {
  static const List<String> supportedClients = [
    'cursor',
    'vscode',
    'claude',
    'antigravity',
  ];

  String resolveConfigPath({
    required String client,
    required String projectPath,
    String? customPath,
  }) {
    if (customPath != null && customPath.trim().isNotEmpty) {
      return p.normalize(p.absolute(customPath.trim()));
    }
    final absProject = p.normalize(p.absolute(projectPath));
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';

    switch (client.toLowerCase()) {
      case 'cursor':
        return p.join(absProject, '.cursor', 'mcp.json');
      case 'vscode':
        return p.join(absProject, '.vscode', 'mcp.json');
      case 'claude':
        if (Platform.isMacOS) {
          return p.join(
            home,
            'Library',
            'Application Support',
            'Claude',
            'claude_desktop_config.json',
          );
        }
        if (Platform.isWindows) {
          final appData = Platform.environment['APPDATA'] ?? home;
          return p.join(appData, 'Claude', 'claude_desktop_config.json');
        }
        return p.join(home, '.config', 'Claude', 'claude_desktop_config.json');
      case 'antigravity':
        return p.join(home, '.gemini', 'antigravity', 'mcp_config.json');
      default:
        throw ArgumentError(
          'Unsupported client "$client". Choose one of: ${supportedClients.join(', ')}.',
        );
    }
  }

  IdeLinkResult link({
    required String client,
    required String projectPath,
    String? mcpDir,
    String? customConfigPath,
    bool includeMetaMcp = false,
    bool dryRun = false,
  }) {
    final absProject = p.normalize(p.absolute(projectPath));
    final effectiveMcpDir = mcpDir != null && mcpDir.trim().isNotEmpty
        ? p.normalize(p.absolute(mcpDir.trim()))
        : p.join(absProject, '.dev-mcp');

    final reportFile = File(p.join(effectiveMcpDir, 'capability-report.json'));
    if (!reportFile.existsSync()) {
      throw StateError(
        'No capability-report.json found at ${reportFile.path}. Run `dev-mcp generate` first.',
      );
    }
    final report = CapabilityReport.fromJson(
      jsonDecode(reportFile.readAsStringSync()) as Map<String, dynamic>,
    );

    final configPath = resolveConfigPath(
      client: client,
      projectPath: absProject,
      customPath: customConfigPath,
    );
    final isVscode = client.toLowerCase() == 'vscode';
    final rootKey = isVscode ? 'servers' : 'mcpServers';
    final serverKey = _safeIdentifier(report.projectName);
    final serverPath = p.join(effectiveMcpDir, 'bin', 'server.dart');

    final envMap = <String, String>{
      'BASE_URL': report.baseUrl,
      if (report.authEnvVar.isNotEmpty)
        report.authEnvVar: Platform.environment[report.authEnvVar] ??
            '<SET_YOUR_${report.authEnvVar}>',
    };

    final entry = <String, dynamic>{
      if (isVscode) 'type': 'stdio',
      'command': 'dart',
      'args': ['run', serverPath],
      'env': envMap,
    };

    final current = _readJsonMapOrEmpty(File(configPath));
    final servers = Map<String, dynamic>.from(
      (current[rootKey] as Map?) ?? const {},
    );
    servers[serverKey] = entry;
    if (includeMetaMcp) {
      servers['dev-mcp-control-plane'] = {
        if (isVscode) 'type': 'stdio',
        'command': 'dev-mcp',
        'args': ['mcp', absProject],
      };
    }
    current[rootKey] = servers;

    String? backupPath;
    if (!dryRun) {
      backupPath = _writeWithBackup(File(configPath), current);
    }

    return IdeLinkResult(
      client: client.toLowerCase(),
      configPath: configPath,
      serverKey: serverKey,
      action: 'linked',
      backupPath: backupPath,
      dryRun: dryRun,
    );
  }

  IdeLinkResult unlink({
    required String client,
    required String projectPath,
    String? customConfigPath,
    bool dryRun = false,
  }) {
    final absProject = p.normalize(p.absolute(projectPath));
    final configPath = resolveConfigPath(
      client: client,
      projectPath: absProject,
      customPath: customConfigPath,
    );
    final file = File(configPath);
    final serverKey = _safeIdentifier(p.basename(absProject));
    if (!file.existsSync()) {
      return IdeLinkResult(
        client: client.toLowerCase(),
        configPath: configPath,
        serverKey: serverKey,
        action: 'not_found',
        dryRun: dryRun,
      );
    }

    final isVscode = client.toLowerCase() == 'vscode';
    final rootKey = isVscode ? 'servers' : 'mcpServers';
    final current = _readJsonMapOrEmpty(file);
    final servers = Map<String, dynamic>.from(
      (current[rootKey] as Map?) ?? const {},
    );

    final reportFile = File(p.join(absProject, '.dev-mcp', 'capability-report.json'));
    var resolvedKey = serverKey;
    if (reportFile.existsSync()) {
      try {
        final report = CapabilityReport.fromJson(
          jsonDecode(reportFile.readAsStringSync()) as Map<String, dynamic>,
        );
        resolvedKey = _safeIdentifier(report.projectName);
      } catch (_) {}
    }

    final removed = servers.remove(resolvedKey) != null;
    current[rootKey] = servers;

    String? backupPath;
    if (removed && !dryRun) {
      backupPath = _writeWithBackup(file, current);
    }

    return IdeLinkResult(
      client: client.toLowerCase(),
      configPath: configPath,
      serverKey: resolvedKey,
      action: removed ? 'unlinked' : 'not_present',
      backupPath: backupPath,
      dryRun: dryRun,
    );
  }

  Map<String, dynamic> _readJsonMapOrEmpty(File file) {
    if (!file.existsSync()) return {};
    final raw = file.readAsStringSync().trim();
    if (raw.isEmpty) return {};
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return {};
  }

  String? _writeWithBackup(File file, Map<String, dynamic> data) {
    file.parent.createSync(recursive: true);
    String? backupPath;
    if (file.existsSync()) {
      backupPath = '${file.path}.bak';
      file.copySync(backupPath);
    }
    const encoder = JsonEncoder.withIndent('  ');
    file.writeAsStringSync('${encoder.convert(data)}\n');
    return backupPath;
  }

  String _safeIdentifier(String input) {
    final clean = input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    final trimmed = clean.replaceAll(RegExp(r'^_+|_+$'), '');
    return trimmed.isEmpty ? 'dev_mcp_project' : trimmed;
  }
}
