import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'capability_scanner.dart';
import 'scanner_utils.dart';

/// Scans declarative `.dev-mcp/rules.yaml` files so any custom folder layout or
/// unsupported tech stack can expose MCP capabilities without altering source code.
class RulesScanner implements CapabilityScanner {
  @override
  String get id => 'custom_rules';

  @override
  bool supports(ProjectProfile profile) => true;

  @override
  List<CapabilityOperation> scan(Directory rootDir, ProjectProfile profile) {
    final rulesFile = File(p.join(rootDir.path, '.dev-mcp', 'rules.yaml'));
    if (!rulesFile.existsSync()) return const [];

    try {
      final decoded = loadYaml(rulesFile.readAsStringSync());
      if (decoded is! YamlMap) return const [];

      final ops = <CapabilityOperation>[];

      // 1. Explicit `operations:` declared in `.dev-mcp/rules.yaml`
      final rawOps = decoded['operations'];
      if (rawOps is YamlList) {
        for (var i = 0; i < rawOps.length; i++) {
          final item = rawOps[i];
          if (item is! YamlMap) continue;
          final op = _parseExplicitOperation(item, i);
          if (op != null) ops.add(op);
        }
      }

      // 2. Pattern-based `rules:` scanning files in the repo
      final rawRules = decoded['rules'];
      if (rawRules is YamlList) {
        for (var i = 0; i < rawRules.length; i++) {
          final rule = rawRules[i];
          if (rule is! YamlMap) continue;
          ops.addAll(_applyPatternRule(rootDir, rule, i));
        }
      }

      return ops;
    } catch (_) {
      return const [];
    }
  }

  CapabilityOperation? _parseExplicitOperation(YamlMap item, int index) {
    final kind = (item['kind']?.toString() ?? 'cli').toLowerCase();
    final toolName = toSnakeCase(item['toolName']?.toString() ?? 'custom_tool_$index');
    final description = item['description']?.toString() ?? 'Custom operation $toolName';
    final safety = OperationSafety.fromString(item['safety']?.toString() ?? 'readOnly');
    final params = _parseParams(item['parameters']);

    if (kind == 'http') {
      final method = (item['method']?.toString() ?? 'GET').toUpperCase();
      final path = normalizeRoutePath(item['path']?.toString() ?? '/');
      return CapabilityOperation(
        id: 'rules_http_${toolName}_$index',
        toolName: toolName,
        method: method,
        path: path,
        summary: item['summary']?.toString() ?? '$method $path',
        description: description,
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
        parameters: params,
        sourceFile: '.dev-mcp/rules.yaml',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: method,
          path: path,
          parameters: params,
        ),
      );
    }

    if (kind == 'handler') {
      final handlerPath = item['handler']?.toString().trim() ?? '';
      if (handlerPath.isEmpty) return null;
      final runtime = item['runtime']?.toString().trim() ?? '';
      final workingDir = item['workingDirectory']?.toString() ?? '.';
      final path = 'handler://rules/$toolName';
      return CapabilityOperation(
        id: 'rules_handler_${toolName}_$index',
        toolName: toolName,
        method: 'HANDLER',
        path: path,
        summary: item['summary']?.toString() ?? description,
        description: description,
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
        parameters: params,
        sourceFile: '.dev-mcp/rules.yaml',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'HANDLER',
          path: path,
          parameters: params,
        ),
        metadata: {
          'handler': handlerPath,
          if (runtime.isNotEmpty) 'runtime': runtime,
          'workingDirectory': workingDir,
        },
      );
    }

    final executable = item['executable']?.toString() ?? '';
    if (executable.isEmpty) return null;
    final baseArgs = item['args'] is YamlList
        ? (item['args'] as YamlList).map((e) => e.toString()).toList()
        : const <String>[];
    final workingDir = item['workingDirectory']?.toString() ?? '.';
    final path = 'cli://rules/$toolName';

    return CapabilityOperation(
      id: 'rules_cli_${toolName}_$index',
      toolName: toolName,
      method: 'CLI',
      path: path,
      summary: item['summary']?.toString() ?? description,
      description: description,
      safety: safety,
      enabled: safety == OperationSafety.readOnly,
      requiresConfirmation: safety == OperationSafety.destructive,
      source: OperationSource.rules,
      parameters: params,
      sourceFile: '.dev-mcp/rules.yaml',
      sourceLine: 1,
      fingerprint: computeOperationFingerprint(
        method: 'CLI',
        path: path,
        parameters: params,
      ),
      metadata: {
        'executable': executable,
        'baseArgs': baseArgs,
        'workingDirectory': workingDir,
      },
    );
  }

  List<CapabilityOperation> _applyPatternRule(
    Directory rootDir,
    YamlMap rule,
    int ruleIndex,
  ) {
    final extensions = rule['extensions'] is YamlList
        ? (rule['extensions'] as YamlList)
            .map((e) => e.toString().toLowerCase())
            .toSet()
        : {'.dart', '.ts', '.js', '.py', '.go', '.rs', '.java', '.kt'};
    final pathContains = rule['pathContains']?.toString() ?? '';
    final patternStr = rule['pattern']?.toString() ?? '';
    if (patternStr.isEmpty) return const [];

    final regex = RegExp(patternStr, multiLine: true);
    final defaultMethod = (rule['method']?.toString() ?? 'GET').toUpperCase();
    final kind = (rule['kind']?.toString() ?? 'http').toLowerCase();
    final executable = rule['executable']?.toString() ?? '';
    final files = collectSourceFiles(rootDir, extensions: extensions);
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final relPath = p.relative(file.path, from: rootDir.path);
      if (pathContains.isNotEmpty &&
          !relPath.replaceAll('\\', '/').contains(pathContains)) {
        continue;
      }

      String content;
      try {
        content = file.readAsStringSync();
      } catch (_) {
        continue;
      }

      for (final match in regex.allMatches(content)) {
        final rawMethod = _groupOrNull(match, 'method') ?? defaultMethod;
        final method = kind == 'cli' ? 'CLI' : rawMethod.toUpperCase();
        final rawPath = _groupOrNull(match, 'path') ??
            (match.groupCount >= 1 ? (match.group(1) ?? '/') : '/');
        final rawName = _groupOrNull(match, 'name');

        if (kind == 'cli') {
          if (executable.isEmpty) continue;
          final target = (rawName ?? rawPath).trim();
          final toolName = toSnakeCase('run_$target');
          final cliPath = 'cli://rules/$toolName';
          ops.add(
            CapabilityOperation(
              id: 'rules_pat_${ruleIndex}_$toolName',
              toolName: toolName,
              method: 'CLI',
              path: cliPath,
              summary: 'Run $target (from $relPath)',
              description: 'Custom rule CLI command "$target"',
              safety: OperationSafety.write,
              enabled: false,
              requiresConfirmation: false,
              source: OperationSource.rules,
              parameters: const [],
              sourceFile: relPath,
              sourceLine: lineNumberForOffset(content, match.start),
              fingerprint: computeOperationFingerprint(
                method: 'CLI',
                path: cliPath,
                parameters: const [],
              ),
              metadata: {
                'executable': executable,
                'baseArgs': [target],
                'workingDirectory': '.',
              },
            ),
          );
        } else {
          final normPath = normalizeRoutePath(rawPath);
          final params = extractPathParams(normPath);
          final toolName = rawName != null && rawName.isNotEmpty
              ? toSnakeCase(rawName)
              : buildToolName(method, normPath);
          ops.add(
            CapabilityOperation(
              id: 'rules_pat_${ruleIndex}_${method.toLowerCase()}_${toSnakeCase(normPath)}',
              toolName: toolName,
              method: method,
              path: normPath,
              summary: '$method $normPath (custom rule)',
              description: 'Discovered by .dev-mcp/rules.yaml in $relPath',
              safety: OperationSafety.write,
              enabled: false,
              requiresConfirmation: false,
              source: OperationSource.rules,
              parameters: params,
              sourceFile: relPath,
              sourceLine: lineNumberForOffset(content, match.start),
              fingerprint: computeOperationFingerprint(
                method: method,
                path: normPath,
                parameters: params,
              ),
            ),
          );
        }
      }
    }

    return ops;
  }

  String? _groupOrNull(RegExpMatch match, String name) {
    if (!match.groupNames.contains(name)) return null;
    return match.namedGroup(name);
  }

  List<ParameterSpec> _parseParams(dynamic raw) {
    if (raw is! YamlList) return const [];
    final out = <ParameterSpec>[];
    for (final item in raw) {
      if (item is! YamlMap) continue;
      out.add(
        ParameterSpec(
          name: item['name']?.toString() ?? 'arg',
          location: ParameterLocation.fromString(
            item['location']?.toString() ?? 'query',
          ),
          type: item['type']?.toString() ?? 'string',
          required: item['required'] == true,
          description: item['description']?.toString() ?? '',
        ),
      );
    }
    return out;
  }
}
