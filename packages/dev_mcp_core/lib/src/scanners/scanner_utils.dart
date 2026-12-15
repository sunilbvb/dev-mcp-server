import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/capability_report.dart';

const Set<String> _ignoredDirs = {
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
};

/// Recursively lists files in [rootDir] matching [extensions], skipping build/vendor dirs.
List<File> collectSourceFiles(
  Directory rootDir, {
  required Set<String> extensions,
}) {
  final files = <File>[];
  if (!rootDir.existsSync()) return files;

  void visit(Directory dir) {
    for (final entity in dir.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        if (_ignoredDirs.contains(name)) continue;
        visit(entity);
      } else if (entity is File) {
        final ext = p.extension(name).toLowerCase();
        if (extensions.contains(ext)) {
          files.add(entity);
        }
      }
    }
  }

  visit(rootDir);
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// Normalizes a route path so leading/trailing slashes and param syntax match cleanly.
String normalizeRoutePath(String rawPath) {
  var path = rawPath.trim();
  if (path.isEmpty) return '/';
  if (!path.startsWith('/')) path = '/$path';
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path.replaceAll(RegExp(r'/+'), '/');
}

/// Joins an optional mount prefix and route path safely.
String joinRoutePaths(String prefix, String routePath) {
  final cleanPrefix = prefix.trim();
  if (cleanPrefix.isEmpty || cleanPrefix == '/') {
    return normalizeRoutePath(routePath);
  }
  if (routePath.trim().isEmpty || routePath.trim() == '/') {
    return normalizeRoutePath(cleanPrefix);
  }
  return normalizeRoutePath('$cleanPrefix/$routePath');
}

/// Extracts `:id` and `{id}` path parameters from a route path.
List<ParameterSpec> extractPathParams(String routePath) {
  final seen = <String>{};
  final params = <ParameterSpec>[];
  final regex = RegExp(r'(?::([A-Za-z_][A-Za-z0-9_]*)|\{([A-Za-z_][A-Za-z0-9_]*)\})');
  for (final match in regex.allMatches(routePath)) {
    final name = match.group(1) ?? match.group(2) ?? '';
    if (name.isEmpty || !seen.add(name)) continue;
    params.add(
      ParameterSpec(
        name: name,
        location: ParameterLocation.path,
        type: 'string',
        required: true,
        description: 'Path parameter $name',
      ),
    );
  }
  return params;
}

/// Builds a stable snake_case MCP tool name from HTTP method and path.
String buildToolName(String method, String routePath) {
  final verb = switch (method.toUpperCase()) {
    'GET' => _looksLikeCollection(routePath) ? 'list' : 'get',
    'POST' => 'create',
    'PUT' => 'replace',
    'PATCH' => 'update',
    'DELETE' => 'delete',
    _ => method.toLowerCase(),
  };

  final segments = normalizeRoutePath(routePath)
      .split('/')
      .where((s) => s.isNotEmpty && s != 'api' && !RegExp(r'^v\d+$').hasMatch(s))
      .map((s) {
        if (s.startsWith(':') || (s.startsWith('{') && s.endsWith('}'))) {
          final clean = s.replaceAll(RegExp(r'[:{}]'), '');
          return 'by_${toSnakeCase(clean)}';
        }
        return toSnakeCase(s);
      })
      .where((s) => s.isNotEmpty)
      .toList();

  if (segments.isEmpty) return '${verb}_root';
  return '${verb}_${segments.join('_')}';
}

bool _looksLikeCollection(String routePath) {
  final segments = normalizeRoutePath(routePath).split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return false;
  final last = segments.last;
  return !last.startsWith(':') && !last.startsWith('{');
}

/// Converts camelCase, PascalCase, or kebab-case to snake_case.
String toSnakeCase(String input) {
  final replaced = input
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
      .toLowerCase();
  return replaced.replaceAll(RegExp(r'^_+|_+$'), '');
}

/// Computes a deterministic SHA-256 fingerprint for drift detection.
String computeOperationFingerprint({
  required String method,
  required String path,
  required List<ParameterSpec> parameters,
}) {
  final canonical = jsonEncode({
    'method': method.toUpperCase(),
    'path': normalizeRoutePath(path),
    'parameters': parameters
        .map((p) => {
              'name': p.name,
              'location': p.location.name,
              'type': p.type,
              'required': p.required,
            })
        .toList(),
  });
  return sha256.convert(utf8.encode(canonical)).toString().substring(0, 16);
}

/// Returns 1-based line number for a character offset in [content].
int lineNumberForOffset(String content, int offset) {
  if (offset <= 0) return 1;
  var line = 1;
  final limit = offset.clamp(0, content.length);
  for (var i = 0; i < limit; i++) {
    if (content.codeUnitAt(i) == 10) line++;
  }
  return line;
}
