import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Reads, updates, and persists `.dev-mcp/rules.yaml` safely so AI agents and
/// CLI workflows can register custom operations for non-standard codebases.
class RulesFileManager {
  /// Appends or updates an explicit operation in `<projectPath>/.dev-mcp/rules.yaml`.
  File upsertOperation({
    required String projectPath,
    required CapabilityOperation operation,
  }) {
    return upsertOperations(
      projectPath: projectPath,
      operations: [operation],
    );
  }

  /// Appends or updates multiple operations in `<projectPath>/.dev-mcp/rules.yaml`
  /// while preserving existing `operations:` and `rules:` sections.
  File upsertOperations({
    required String projectPath,
    required List<CapabilityOperation> operations,
  }) {
    final rulesFile = File(p.join(projectPath, '.dev-mcp', 'rules.yaml'));
    rulesFile.parent.createSync(recursive: true);

    final existingOps = <Map<String, dynamic>>[];
    final existingRules = <Map<String, dynamic>>[];

    if (rulesFile.existsSync()) {
      try {
        final decoded = loadYaml(rulesFile.readAsStringSync());
        if (decoded is YamlMap) {
          final rawOps = decoded['operations'];
          if (rawOps is YamlList) {
            for (final item in rawOps) {
              final plain = _yamlToPlain(item);
              if (plain is Map<String, dynamic>) {
                existingOps.add(plain);
              }
            }
          }
          final rawRules = decoded['rules'];
          if (rawRules is YamlList) {
            for (final item in rawRules) {
              final plain = _yamlToPlain(item);
              if (plain is Map<String, dynamic>) {
                existingRules.add(plain);
              }
            }
          }
        }
      } catch (_) {}
    }

    for (final op in operations) {
      final entry = _operationToRuleEntry(op);
      final idx = existingOps.indexWhere((e) => e['toolName'] == entry['toolName']);
      if (idx >= 0) {
        existingOps[idx] = entry;
      } else {
        existingOps.add(entry);
      }
    }

    final buffer = StringBuffer()
      ..writeln('# Managed by dev-mcp-server (.dev-mcp/rules.yaml)')
      ..writeln('# Custom operations for non-standard layouts & unsupported frameworks')
      ..writeln();

    buffer.writeln('operations:');
    if (existingOps.isEmpty) {
      buffer.writeln('  []');
    } else {
      for (final op in existingOps) {
        _writeYamlMapItem(buffer, op, indent: 2);
      }
    }

    if (existingRules.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('rules:');
      for (final rule in existingRules) {
        _writeYamlMapItem(buffer, rule, indent: 2);
      }
    }

    rulesFile.writeAsStringSync(buffer.toString());
    return rulesFile;
  }

  Map<String, dynamic> _operationToRuleEntry(CapabilityOperation op) {
    final upperMethod = op.method.toUpperCase();
    final isCli = upperMethod == 'CLI';
    final isHandler = upperMethod == 'HANDLER';
    final entry = <String, dynamic>{
      'kind': isHandler ? 'handler' : (isCli ? 'cli' : 'http'),
      'toolName': toSnakeCase(op.toolName),
      'summary': op.summary,
      'description': op.description,
      'safety': op.safety.name,
    };

    if (isHandler) {
      entry['handler'] =
          op.metadata['handler']?.toString() ?? '.dev-mcp/handlers/${toSnakeCase(op.toolName)}.dart';
      final runtime = op.metadata['runtime']?.toString();
      if (runtime != null && runtime.isNotEmpty) {
        entry['runtime'] = runtime;
      }
      final wd = op.metadata['workingDirectory']?.toString();
      if (wd != null && wd.isNotEmpty && wd != '.') {
        entry['workingDirectory'] = wd;
      }
    } else if (isCli) {
      entry['executable'] = op.metadata['executable']?.toString() ?? 'sh';
      entry['args'] = (op.metadata['baseArgs'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      final wd = op.metadata['workingDirectory']?.toString();
      if (wd != null && wd.isNotEmpty && wd != '.') {
        entry['workingDirectory'] = wd;
      }
    } else {
      entry['method'] = upperMethod;
      entry['path'] = normalizeRoutePath(op.path);
    }

    if (op.parameters.isNotEmpty) {
      entry['parameters'] = op.parameters
          .map(
            (param) => {
              'name': param.name,
              'location': param.location.name,
              'type': param.type,
              'required': param.required,
              if (param.description.isNotEmpty) 'description': param.description,
            },
          )
          .toList();
    }

    return entry;
  }

  void _writeYamlMapItem(
    StringBuffer out,
    Map<String, dynamic> map, {
    required int indent,
  }) {
    final pad = ' ' * indent;
    var first = true;
    for (final entry in map.entries) {
      final prefix = first ? '$pad- ' : '$pad  ';
      first = false;
      final val = entry.value;
      if (val is List) {
        if (val.isEmpty) {
          out.writeln('$prefix${entry.key}: []');
        } else if (val.every((e) => e is! Map && e is! List)) {
          final encoded = val.map((e) => jsonEncode(e.toString())).join(', ');
          out.writeln('$prefix${entry.key}: [$encoded]');
        } else {
          out.writeln('$prefix${entry.key}:');
          for (final item in val) {
            if (item is Map<String, dynamic>) {
              _writeYamlMapItem(out, item, indent: indent + 4);
            } else {
              out.writeln('$pad    - ${jsonEncode(item)}');
            }
          }
        }
      } else if (val is bool || val is num) {
        out.writeln('$prefix${entry.key}: $val');
      } else {
        out.writeln('$prefix${entry.key}: ${jsonEncode(val.toString())}');
      }
    }
  }

  dynamic _yamlToPlain(dynamic value) {
    if (value is YamlMap || value is Map) {
      final out = <String, dynamic>{};
      for (final entry in (value as Map).entries) {
        out[entry.key.toString()] = _yamlToPlain(entry.value);
      }
      return out;
    }
    if (value is YamlList || value is List) {
      return (value as List).map(_yamlToPlain).toList();
    }
    return value;
  }
}
