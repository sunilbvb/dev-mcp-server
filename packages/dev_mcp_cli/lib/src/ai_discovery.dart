import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Uses a secret-safe project snapshot + Gemini API to discover MCP capabilities
/// when deterministic scanners find none or encounter custom/unfamiliar architectures.
class AiDiscoveryService {
  AiDiscoveryService({
    http.Client? httpClient,
    SafetyClassifier? safetyClassifier,
    WorkflowGrouper? workflowGrouper,
  })  : _http = httpClient ?? http.Client(),
        _safetyClassifier = safetyClassifier ?? SafetyClassifier(),
        _workflowGrouper = workflowGrouper ?? WorkflowGrouper();

  final http.Client _http;
  final SafetyClassifier _safetyClassifier;
  final WorkflowGrouper _workflowGrouper;

  static const Set<String> _ignoredDirs = {
    '.git',
    '.dart_tool',
    '.dev-mcp',
    '.venv',
    'venv',
    '__pycache__',
    'node_modules',
    'dist',
    'build',
    '.next',
    '.idea',
    'coverage',
    'Pods',
  };

  static const Set<String> _manifestNames = {
    'pubspec.yaml',
    'melos.yaml',
    'package.json',
    'pyproject.toml',
    'requirements.txt',
    'go.mod',
    'Cargo.toml',
    'pom.xml',
    'build.gradle',
    'build.gradle.kts',
    'composer.json',
    'Gemfile',
    'mix.exs',
    'Makefile',
    'justfile',
    'Justfile',
    'Taskfile.yml',
    'Taskfile.yaml',
    'Dockerfile',
    'docker-compose.yml',
    'docker-compose.yaml',
    'compose.yml',
    'compose.yaml',
    'l10n.yaml',
  };

  /// Returns true when deterministic scanners only produced baseline inspection
  /// tools (or nothing) and no executable HTTP/CLI/DB capabilities were found.
  bool needsAiFallback(CapabilityReport report) {
    return !report.operations.any(
      (op) => op.method != 'INSPECT',
    );
  }

  /// Builds a secret-safe snapshot of the directory tree and non-secret manifests/entrypoints.
  Map<String, dynamic> buildSafeProjectSnapshot(Directory rootDir) {
    final files = <String>[];
    final snippets = <String, String>{};
    var totalChars = 0;
    const maxTotalChars = 24000;

    void visit(Directory dir, int depth) {
      if (depth > 5 || files.length >= 150) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      entries.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in entries) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (_ignoredDirs.contains(name)) continue;
          visit(entity, depth + 1);
        } else if (entity is File) {
          final rel = p.relative(entity.path, from: rootDir.path).replaceAll('\\', '/');
          if (_isSecretFile(name)) continue;
          files.add(rel);

          if (totalChars < maxTotalChars && _shouldIncludeSnippet(name, rel)) {
            try {
              var text = entity.readAsStringSync();
              if (text.length > 3000) {
                text = '${text.substring(0, 3000)}\n... [truncated]';
              }
              snippets[rel] = text;
              totalChars += text.length;
            } catch (_) {}
          }
        }
      }
    }

    visit(rootDir, 0);

    return {
      'projectName': p.basename(rootDir.path),
      'fileTree': files,
      'fileSnippets': snippets,
    };
  }

  /// Calls Gemini API to propose operations and merges them safely into [baseReport].
  Future<CapabilityReport> discover({
    required Directory rootDir,
    required CapabilityReport baseReport,
    required String geminiApiKey,
    String model = 'gemini-2.5-flash',
  }) async {
    final key = geminiApiKey.trim();
    if (key.isEmpty) {
      throw ArgumentError('A Gemini API key is required for --ai-discover.');
    }

    final snapshot = buildSafeProjectSnapshot(rootDir);
    final prompt = '''
You are an expert MCP server architect. Analyze this secret-safe project snapshot and propose candidate MCP tool capabilities.
Return STRICT JSON matching:
{
  "detectedStacks": ["..."],
  "architectureHints": ["..."],
  "operations": [
    {
      "toolName": "snake_case_tool_name",
      "kind": "http" | "cli",
      "method": "GET" | "POST" | "PUT" | "PATCH" | "DELETE" | "CLI",
      "path": "/route/path",
      "executable": "binary_if_cli",
      "args": ["arg1"],
      "summary": "Short summary",
      "description": "Clear LLM-ready description",
      "sourceFile": "relative/path",
      "parameters": [
        {"name": "param", "location": "query" | "path" | "body" | "header", "type": "string", "required": false, "description": "..."}
      ]
    }
  ]
}
Only propose real capabilities grounded in the provided files.

Snapshot:
${jsonEncode(snapshot)}
''';

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$key',
    );
    final resp = await _http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': prompt},
            ],
          },
        ],
        'generationConfig': {
          'temperature': 0.1,
          'responseMimeType': 'application/json',
        },
      }),
    );

    if (resp.statusCode >= 400) {
      throw StateError('Gemini AI discovery error (${resp.statusCode}): ${resp.body}');
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List<dynamic>? ?? const [];
    if (candidates.isEmpty) {
      throw StateError('Gemini returned no candidates during AI discovery.');
    }
    final parts = (candidates.first['content']?['parts'] as List<dynamic>?) ?? const [];
    final rawText = parts.map((e) => e['text']?.toString() ?? '').join('\n').trim();
    if (rawText.isEmpty) {
      return baseReport;
    }

    final aiJson = jsonDecode(rawText) as Map<String, dynamic>;
    return mergeDiscoveredPayload(baseReport, aiJson);
  }

  /// Parses an AI discovery JSON payload, applies [SafetyClassifier], and merges into [baseReport].
  CapabilityReport mergeDiscoveredPayload(
    CapabilityReport baseReport,
    Map<String, dynamic> aiPayload,
  ) {
    final extraStacks = (aiPayload['detectedStacks'] as List<dynamic>? ?? const [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final extraHints = (aiPayload['architectureHints'] as List<dynamic>? ?? const [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final existingByKey = <String>{
      for (final op in baseReport.operations)
        op.method == 'CLI' ? op.toolName : '${op.method.toUpperCase()} ${op.path}',
    };

    final addedOps = <CapabilityOperation>[];
    final rawOps = aiPayload['operations'] as List<dynamic>? ?? const [];
    for (var i = 0; i < rawOps.length; i++) {
      final item = rawOps[i];
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);

      final kind = (map['kind']?.toString() ?? 'http').toLowerCase();
      final method = kind == 'cli'
          ? 'CLI'
          : (map['method']?.toString() ?? 'GET').toUpperCase();
      final rawName = (map['toolName']?.toString() ?? 'ai_tool_$i')
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
      final toolName = rawName.isEmpty ? 'ai_tool_$i' : rawName;
      final path = kind == 'cli'
          ? 'cli://ai/$toolName'
          : (map['path']?.toString().trim().isNotEmpty == true
              ? map['path'].toString().trim()
              : '/');
      final dedupeKey = method == 'CLI' ? toolName : '$method $path';
      if (existingByKey.contains(dedupeKey)) continue;
      existingByKey.add(dedupeKey);

      final params = (map['parameters'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((pItem) => ParameterSpec.fromJson(Map<String, dynamic>.from(pItem)))
          .toList();

      final metadata = <String, dynamic>{};
      if (kind == 'cli') {
        final exe = map['executable']?.toString().trim() ?? '';
        if (exe.isEmpty) continue;
        metadata['executable'] = exe;
        metadata['baseArgs'] = (map['args'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        metadata['workingDirectory'] = '.';
      }

      final candidate = CapabilityOperation(
        id: 'ai_${method.toLowerCase()}_$toolName',
        toolName: toolName,
        method: method,
        path: path,
        summary: map['summary']?.toString() ?? toolName,
        description: map['description']?.toString() ?? 'Discovered by AI fallback',
        safety: OperationSafety.write,
        enabled: false,
        requiresConfirmation: false,
        source: OperationSource.aiDiscovery,
        parameters: params,
        sourceFile: map['sourceFile']?.toString() ?? '',
        sourceLine: 1,
        fingerprint: 'ai:$method:$path:$toolName',
        metadata: metadata,
      );

      addedOps.add(_safetyClassifier.classify(candidate));
    }

    final mergedOps = [...baseReport.operations, ...addedOps];
    final groups = _workflowGrouper.group(mergedOps);
    final opToGroup = <String, String>{};
    for (final g in groups) {
      for (final opId in g.operationIds) {
        opToGroup[opId] = g.id;
      }
    }
    final finalOps = mergedOps
        .map((op) => op.copyWith(groupId: opToGroup[op.id]))
        .toList();

    final stacks = {...baseReport.detectedStacks, ...extraStacks}.toList();
    final existingProfile = baseReport.profile ?? const ProjectProfile();
    final updatedProfile = existingProfile.copyWith(
      detectedStacks: stacks,
      architectureHints: {
        ...existingProfile.architectureHints,
        ...extraHints,
        if (addedOps.isNotEmpty) 'ai-discovered',
      }.toList(),
    );

    return baseReport.copyWith(
      detectedStacks: stacks,
      operations: finalOps,
      groups: groups,
      profile: updatedProfile,
    );
  }

  bool _isSecretFile(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower == '.env' ||
        lower.startsWith('.env.local') ||
        lower.startsWith('.env.prod')) {
      return true;
    }
    return lower.endsWith('.pem') ||
        lower.endsWith('.key') ||
        lower.endsWith('.p12') ||
        lower.endsWith('.pfx') ||
        lower.endsWith('.jks') ||
        lower.endsWith('.keystore') ||
        lower.endsWith('.tfvars') ||
        lower.startsWith('id_rsa') ||
        lower.contains('secret') ||
        lower.contains('credential');
  }

  bool _shouldIncludeSnippet(String fileName, String relPath) {
    if (_manifestNames.contains(fileName)) return true;
    final lower = relPath.toLowerCase();
    final base = fileName.toLowerCase();
    if (base.startsWith('readme') ||
        base.endsWith('.csproj') ||
        base.endsWith('.graphql') ||
        base.endsWith('.gql') ||
        base.endsWith('.proto') ||
        base.endsWith('.sh')) {
      return true;
    }
    if (lower.endsWith('main.dart') ||
        lower.endsWith('main.go') ||
        lower.endsWith('main.rs') ||
        lower.endsWith('main.py') ||
        lower.endsWith('program.cs') ||
        lower.endsWith('routes.rb') ||
        lower.endsWith('router.ex') ||
        lower.endsWith('app.ts') ||
        lower.endsWith('app.js') ||
        lower.endsWith('index.ts') ||
        lower.endsWith('index.js') ||
        lower.endsWith('server.ts') ||
        lower.endsWith('server.js')) {
      return true;
    }
    // Include non-standard route, controller, handler, API, CLI, and script files.
    return RegExp(
      r'(route|controller|handler|endpoint|api|cli|cmd|script|worker)',
    ).hasMatch(lower);
  }
}
