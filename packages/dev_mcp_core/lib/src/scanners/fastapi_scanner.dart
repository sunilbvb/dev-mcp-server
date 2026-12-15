import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Scans Python / FastAPI files for routes, Pydantic request models, query/path params, and Depends() auth.
class FastApiScanner {
  static final RegExp _routerPrefixPattern = RegExp(
    r'''([A-Za-z_][A-Za-z0-9_]*)\s*=\s*APIRouter\s*\([^)]*prefix\s*=\s*['"]([^'"]+)['"]''',
  );

  static final RegExp _includeRouterPattern = RegExp(
    r'''include_router\s*\(\s*([A-Za-z_][A-Za-z0-9_.]*)[^)]*prefix\s*=\s*['"]([^'"]+)['"]''',
  );

  static final RegExp _routeDecoratorPattern = RegExp(
    r'''@([A-Za-z_][A-Za-z0-9_]*)\.(get|post|put|patch|delete)\s*\(\s*['"]([^'"]+)['"]([^)]*)\)\s*\n\s*(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([\s\S]*?)\)\s*(?:->[^:]+)?\s*:''',
  );

  static final RegExp _pydanticClassPattern = RegExp(
    r'''class\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*BaseModel\s*\)\s*:([\s\S]*?)(?=\n(?:class|def|async\s+def|@)\b|$)''',
  );

  List<CapabilityOperation> scan(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.py'});
    if (files.isEmpty) return const [];

    final fileContents = <String, String>{};
    final models = <String, List<ParameterSpec>>{};

    for (final file in files) {
      try {
        final content = file.readAsStringSync();
        fileContents[file.path] = content;
        models.addAll(_extractPydanticModels(content));
      } catch (_) {}
    }

    final includePrefixes = _collectIncludePrefixes(fileContents);
    final operations = <CapabilityOperation>[];

    for (final file in files) {
      final content = fileContents[file.path];
      if (content == null || !_looksLikeFastApi(content)) continue;

      final relPath = p.relative(file.path, from: rootDir.path);
      final localRouterPrefixes = <String, String>{};
      for (final m in _routerPrefixPattern.allMatches(content)) {
        localRouterPrefixes[m.group(1)!] = m.group(2)!;
      }

      for (final match in _routeDecoratorPattern.allMatches(content)) {
        final receiver = match.group(1)!;
        final method = match.group(2)!.toUpperCase();
        final rawPath = match.group(3)!;
        final decoratorArgs = match.group(4) ?? '';
        final fnName = match.group(5)!;
        final signatureArgs = match.group(6) ?? '';

        final prefix = localRouterPrefixes[receiver] ??
            includePrefixes[receiver] ??
            '';
        final fullPath = joinRoutePaths(prefix, rawPath);
        final line = lineNumberForOffset(content, match.start);

        final pathParams = extractPathParams(fullPath);
        final pathNames = pathParams.map((e) => e.name).toSet();
        final parsed = _parseSignatureArgs(signatureArgs, pathNames, models);

        final decoratorSummary = _extractDecoratorSummary(decoratorArgs);
        final docstring = _extractDocstring(content, match.end);
        final summary = decoratorSummary.isNotEmpty
            ? decoratorSummary
            : (docstring.isNotEmpty ? docstring : '$method $fullPath ($fnName)');

        final allParams = _dedupeParams([...pathParams, ...parsed.parameters]);
        final id = '${method.toLowerCase()}_${toSnakeCase(fullPath)}';

        operations.add(
          CapabilityOperation(
            id: id,
            toolName: toSnakeCase(fnName),
            method: method,
            path: fullPath,
            summary: summary,
            description: docstring.isNotEmpty ? docstring : summary,
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.fastApi,
            parameters: allParams,
            authHints: parsed.authHints,
            sourceFile: relPath,
            sourceLine: line,
            fingerprint: computeOperationFingerprint(
              method: method,
              path: fullPath,
              parameters: allParams,
            ),
          ),
        );
      }
    }

    return operations;
  }

  bool _looksLikeFastApi(String content) {
    return content.contains('FastAPI') ||
        content.contains('APIRouter') ||
        _routeDecoratorPattern.hasMatch(content);
  }

  Map<String, String> _collectIncludePrefixes(Map<String, String> files) {
    final result = <String, String>{};
    for (final content in files.values) {
      for (final m in _includeRouterPattern.allMatches(content)) {
        final ref = m.group(1)!.split('.').last;
        result[ref] = m.group(2)!;
      }
    }
    return result;
  }

  Map<String, List<ParameterSpec>> _extractPydanticModels(String content) {
    final models = <String, List<ParameterSpec>>{};
    for (final m in _pydanticClassPattern.allMatches(content)) {
      final className = m.group(1)!;
      final body = m.group(2)!;
      final fields = <ParameterSpec>[];

      for (final line in body.split('\n')) {
        final fieldMatch = RegExp(
          r'^\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^=\n#]+)(?:=\s*([^\n#]+))?',
        ).firstMatch(line);
        if (fieldMatch == null) continue;
        final name = fieldMatch.group(1)!;
        if (name.startsWith('_')) continue;
        final rawType = fieldMatch.group(2)!.trim();
        final defaultVal = fieldMatch.group(3)?.trim();
        final isOptional = rawType.contains('Optional') ||
            rawType.contains('None') ||
            defaultVal != null;

        fields.add(
          ParameterSpec(
            name: name,
            location: ParameterLocation.body,
            type: _pythonTypeToJsonType(rawType),
            required: !isOptional,
            description: '$className.$name',
          ),
        );
      }

      if (fields.isNotEmpty) {
        models[className] = fields;
      }
    }
    return models;
  }

  ({List<ParameterSpec> parameters, List<String> authHints}) _parseSignatureArgs(
    String argsText,
    Set<String> pathNames,
    Map<String, List<ParameterSpec>> models,
  ) {
    final params = <ParameterSpec>[];
    final authHints = <String>[];

    for (final rawArg in _splitTopLevelArgs(argsText)) {
      final arg = rawArg.trim();
      if (arg.isEmpty || arg == 'self' || arg == 'cls') continue;

      if (arg.contains('Depends(')) {
        final depMatch = RegExp(r'Depends\(([^)]+)\)').firstMatch(arg);
        if (depMatch != null) {
          authHints.add('Depends(${depMatch.group(1)!.trim()})');
        }
        continue;
      }

      final match = RegExp(
        r'^([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*([^=]+))?(?:=\s*(.+))?$',
      ).firstMatch(arg);
      if (match == null) continue;

      final name = match.group(1)!;
      final typeHint = (match.group(2) ?? 'str').trim();
      final defaultExpr = match.group(3)?.trim();

      if (typeHint == 'Request' || typeHint == 'Response') continue;

      // Expand Pydantic BaseModel into body fields.
      final cleanModelName = typeHint.replaceAll(RegExp(r'Optional\[|\]|\|.*'), '').trim();
      if (models.containsKey(cleanModelName)) {
        params.addAll(models[cleanModelName]!);
        continue;
      }

      final location = pathNames.contains(name)
          ? ParameterLocation.path
          : ParameterLocation.query;
      final isRequired = location == ParameterLocation.path ||
          (defaultExpr == null && !typeHint.contains('Optional'));

      params.add(
        ParameterSpec(
          name: name,
          location: location,
          type: _pythonTypeToJsonType(typeHint),
          required: isRequired,
          description: 'FastAPI parameter $name',
        ),
      );
    }

    return (parameters: params, authHints: authHints);
  }

  List<String> _splitTopLevelArgs(String text) {
    final parts = <String>[];
    final buf = StringBuffer();
    var depth = 0;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '(' || ch == '[' || ch == '{') depth++;
      if (ch == ')' || ch == ']' || ch == '}') depth--;
      if (ch == ',' && depth == 0) {
        parts.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) parts.add(buf.toString());
    return parts;
  }

  String _pythonTypeToJsonType(String pyType) {
    final lower = pyType.toLowerCase();
    if (lower.contains('int')) return 'integer';
    if (lower.contains('float')) return 'number';
    if (lower.contains('bool')) return 'boolean';
    if (lower.contains('list')) return 'array';
    if (lower.contains('dict')) return 'object';
    return 'string';
  }

  String _extractDecoratorSummary(String decoratorArgs) {
    final match = RegExp(r'''summary\s*=\s*['"]([^'"]+)['"]''').firstMatch(decoratorArgs);
    return match?.group(1)?.trim() ?? '';
  }

  String _extractDocstring(String content, int bodyStartOffset) {
    final slice = content.substring(bodyStartOffset);
    final match = RegExp(r'^\s*(?:"""([\s\S]*?)"""|' "'''([\\s\\S]*?)''')").firstMatch(slice);
    final raw = match?.group(1) ?? match?.group(2) ?? '';
    return raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  List<ParameterSpec> _dedupeParams(List<ParameterSpec> input) {
    final seen = <String>{};
    return input.where((p) => seen.add('${p.location.name}:${p.name}')).toList();
  }
}
