import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Result returned by scanning OpenAPI/Swagger documents.
class OpenApiScanResult {
  const OpenApiScanResult({
    required this.operations,
    this.detectedBaseUrl,
  });

  final List<CapabilityOperation> operations;
  final String? detectedBaseUrl;
}

/// Scans OpenAPI 3.x / Swagger 2.0 YAML or JSON specs in a project directory.
class OpenApiScanner {
  static const Set<String> _httpMethods = {
    'get',
    'post',
    'put',
    'patch',
    'delete',
    'head',
    'options',
  };

  OpenApiScanResult scan(Directory rootDir) {
    final candidates = collectSourceFiles(
      rootDir,
      extensions: {'.yaml', '.yml', '.json'},
    ).where((f) {
      final name = p.basename(f.path).toLowerCase();
      return name.contains('openapi') || name.contains('swagger');
    }).toList();

    final operations = <CapabilityOperation>[];
    String? baseUrl;

    for (final file in candidates) {
      final doc = _parseDocument(file);
      if (doc == null || doc['paths'] is! Map) continue;

      baseUrl ??= _extractServerUrl(doc);
      final relPath = p.relative(file.path, from: rootDir.path);
      final paths = _asStringMap(doc['paths']);

      for (final pathEntry in paths.entries) {
        final rawPath = normalizeRoutePath(pathEntry.key);
        final pathItem = _asStringMap(pathEntry.value);
        final sharedParams = _extractParameterList(pathItem['parameters'], doc);

        for (final methodEntry in pathItem.entries) {
          final methodLower = methodEntry.key.toLowerCase();
          if (!_httpMethods.contains(methodLower)) continue;

          final opMap = _asStringMap(methodEntry.value);
          final methodUpper = methodLower.toUpperCase();
          final operationId = opMap['operationId']?.toString();
          final toolName = (operationId != null && operationId.isNotEmpty)
              ? toSnakeCase(operationId)
              : buildToolName(methodUpper, rawPath);

          final params = <ParameterSpec>[
            ...sharedParams,
            ..._extractParameterList(opMap['parameters'], doc),
            ..._extractRequestBodyParams(opMap['requestBody'], doc),
          ];

          // Ensure path parameters exist even if omitted in spec.
          for (final pathParam in extractPathParams(rawPath)) {
            if (!params.any(
              (existing) =>
                  existing.name == pathParam.name &&
                  existing.location == ParameterLocation.path,
            )) {
              params.add(pathParam);
            }
          }

          final summary = opMap['summary']?.toString().trim() ??
              '$methodUpper $rawPath';
          final description = opMap['description']?.toString().trim() ?? summary;
          final authHints = _extractSecurityHints(opMap['security']);
          final id = '${methodUpper.toLowerCase()}_${toSnakeCase(rawPath)}';

          operations.add(
            CapabilityOperation(
              id: id,
              toolName: toolName,
              method: methodUpper,
              path: rawPath,
              summary: summary,
              description: description,
              safety: OperationSafety.write,
              enabled: false,
              requiresConfirmation: false,
              source: OperationSource.openApi,
              parameters: _dedupeParams(params),
              authHints: authHints,
              sourceFile: relPath,
              sourceLine: 1,
              fingerprint: computeOperationFingerprint(
                method: methodUpper,
                path: rawPath,
                parameters: params,
              ),
            ),
          );
        }
      }
    }

    return OpenApiScanResult(operations: operations, detectedBaseUrl: baseUrl);
  }

  Map<String, dynamic>? _parseDocument(File file) {
    try {
      final raw = file.readAsStringSync();
      if (file.path.toLowerCase().endsWith('.json')) {
        final decoded = jsonDecode(raw);
        return decoded is Map ? _asStringMap(decoded) : null;
      }
      final parsed = loadYaml(raw);
      final converted = _yamlToPlain(parsed);
      return converted is Map ? _asStringMap(converted) : null;
    } catch (_) {
      return null;
    }
  }

  String? _extractServerUrl(Map<String, dynamic> doc) {
    final servers = doc['servers'];
    if (servers is List && servers.isNotEmpty) {
      final first = servers.first;
      if (first is Map && first['url'] is String) {
        final url = (first['url'] as String).trim();
        if (url.startsWith('http://') || url.startsWith('https://')) {
          return url;
        }
      }
    }
    return null;
  }

  List<ParameterSpec> _extractParameterList(
    dynamic rawList,
    Map<String, dynamic> rootDoc,
  ) {
    if (rawList is! List) return const [];
    final specs = <ParameterSpec>[];

    for (final item in rawList) {
      final resolved = _resolveRef(item, rootDoc);
      final name = resolved['name']?.toString() ?? '';
      if (name.isEmpty) continue;

      final location = switch (resolved['in']?.toString()) {
        'path' => ParameterLocation.path,
        'header' => ParameterLocation.header,
        _ => ParameterLocation.query,
      };
      final schema = _resolveRef(resolved['schema'], rootDoc);

      specs.add(
        ParameterSpec(
          name: name,
          location: location,
          type: schema['type']?.toString() ?? 'string',
          required:
              (resolved['required'] as bool?) ?? (location == ParameterLocation.path),
          description: resolved['description']?.toString() ?? '',
        ),
      );
    }

    return specs;
  }

  List<ParameterSpec> _extractRequestBodyParams(
    dynamic rawBody,
    Map<String, dynamic> rootDoc,
  ) {
    if (rawBody == null) return const [];
    final body = _resolveRef(rawBody, rootDoc);
    final content = _asStringMap(body['content']);
    final jsonContent = _asStringMap(
      content['application/json'] ??
          (content.values.isNotEmpty ? content.values.first : null),
    );
    final schema = _resolveRef(jsonContent['schema'], rootDoc);
    final properties = _asStringMap(schema['properties']);
    final requiredFields = (schema['required'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toSet();

    final specs = <ParameterSpec>[];
    for (final prop in properties.entries) {
      final propSchema = _resolveRef(prop.value, rootDoc);
      specs.add(
        ParameterSpec(
          name: prop.key,
          location: ParameterLocation.body,
          type: propSchema['type']?.toString() ?? 'string',
          required: requiredFields.contains(prop.key),
          description: propSchema['description']?.toString() ?? '',
        ),
      );
    }
    return specs;
  }

  List<String> _extractSecurityHints(dynamic security) {
    if (security is! List) return const [];
    final hints = <String>[];
    for (final item in security) {
      if (item is Map) {
        for (final key in item.keys) {
          hints.add(key.toString());
        }
      }
    }
    return hints;
  }

  Map<String, dynamic> _resolveRef(dynamic node, Map<String, dynamic> rootDoc) {
    var current = _asStringMap(node);
    var depth = 0;
    while (current['\$ref'] is String && depth < 6) {
      final ref = current['\$ref'] as String;
      if (!ref.startsWith('#/')) break;
      final parts = ref.substring(2).split('/');
      dynamic cursor = rootDoc;
      for (final part in parts) {
        if (cursor is Map && cursor.containsKey(part)) {
          cursor = cursor[part];
        } else {
          cursor = null;
          break;
        }
      }
      if (cursor is Map) {
        current = _asStringMap(cursor);
      } else {
        break;
      }
      depth++;
    }
    return current;
  }

  List<ParameterSpec> _dedupeParams(List<ParameterSpec> input) {
    final seen = <String>{};
    final result = <ParameterSpec>[];
    for (final p in input) {
      final key = '${p.location.name}:${p.name}';
      if (seen.add(key)) result.add(p);
    }
    return result;
  }

  Map<String, dynamic> _asStringMap(dynamic value) {
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    return {};
  }

  dynamic _yamlToPlain(dynamic value) {
    if (value is YamlMap) {
      return value.map((k, v) => MapEntry(k.toString(), _yamlToPlain(v)));
    }
    if (value is YamlList) {
      return value.map(_yamlToPlain).toList();
    }
    return value;
  }
}
