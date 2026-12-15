import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Scans Node.js / Express JS & TS source files for routes, params, and auth middleware.
class ExpressScanner {
  static final RegExp _routePattern = RegExp(
    r'''\b([A-Za-z_][A-Za-z0-9_]*)\.(get|post|put|patch|delete)\s*\(\s*['"`]([^'"`]+)['"`]\s*,''',
  );

  static final RegExp _mountPattern = RegExp(
    r'''\b[A-Za-z_][A-Za-z0-9_]*\.use\s*\(\s*['"`]([^'"`]+)['"`]\s*,\s*([A-Za-z_][A-Za-z0-9_]*)''',
  );

  static final RegExp _importPattern = RegExp(
    r'''(?:const|let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*require\s*\(\s*['"`]([^'"`]+)['"`]\s*\)|import\s+([A-Za-z_][A-Za-z0-9_]*)\s+from\s+['"`]([^'"`]+)['"`]''',
  );

  static final RegExp _portPattern = RegExp(
    r'''\.listen\s*\(\s*(?:process\.env\.[A-Z0-9_]+\s*\|\|\s*)?(\d{2,5})''',
  );

  List<CapabilityOperation> scan(Directory rootDir) {
    final files = collectSourceFiles(
      rootDir,
      extensions: {'.js', '.ts', '.mjs', '.cjs'},
    );
    if (files.isEmpty) return const [];

    final fileContents = <String, String>{};
    for (final file in files) {
      try {
        fileContents[file.path] = file.readAsStringSync();
      } catch (_) {}
    }

    // Collect mount prefixes per file/variable name: e.g. app.use('/api/notes', notesRouter)
    final fileMounts = _resolveMountPrefixes(fileContents);
    final operations = <CapabilityOperation>[];

    for (final file in files) {
      final content = fileContents[file.path];
      if (content == null || !_looksLikeExpressFile(content)) continue;

      final relPath = p.relative(file.path, from: rootDir.path);
      final mountPrefix = fileMounts[file.path] ?? '';

      for (final match in _routePattern.allMatches(content)) {
        final receiver = match.group(1)!;
        final method = match.group(2)!.toUpperCase();
        final rawRoute = match.group(3)!;
        final handlerSnippet = _sliceBalancedCall(content, match.start);

        final effectivePrefix = receiver == 'app' ? '' : mountPrefix;
        final fullPath = joinRoutePaths(effectivePrefix, rawRoute);
        final line = lineNumberForOffset(content, match.start);

        final params = <ParameterSpec>[
          ...extractPathParams(fullPath),
          ..._extractQueryParams(handlerSnippet),
          ..._extractBodyParams(handlerSnippet),
        ];

        final authHints = _extractAuthHints(handlerSnippet);
        final docComment = _extractPrecedingComment(content, match.start);
        final summary = docComment.isNotEmpty ? docComment : '$method $fullPath';
        final toolName = buildToolName(method, fullPath);
        final id = '${method.toLowerCase()}_${toSnakeCase(fullPath)}';

        operations.add(
          CapabilityOperation(
            id: id,
            toolName: toolName,
            method: method,
            path: fullPath,
            summary: summary,
            description: summary,
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.express,
            parameters: _dedupeParams(params),
            authHints: authHints,
            sourceFile: relPath,
            sourceLine: line,
            fingerprint: computeOperationFingerprint(
              method: method,
              path: fullPath,
              parameters: params,
            ),
          ),
        );
      }
    }

    return operations;
  }

  /// Attempts to find a hardcoded `.listen(3000)` port in Express files.
  String? detectBaseUrl(Directory rootDir) {
    final files = collectSourceFiles(
      rootDir,
      extensions: {'.js', '.ts', '.mjs', '.cjs'},
    );
    for (final file in files) {
      final content = file.readAsStringSync();
      final match = _portPattern.firstMatch(content);
      if (match != null) {
        return 'http://localhost:${match.group(1)}';
      }
    }
    return null;
  }

  bool _looksLikeExpressFile(String content) {
    return content.contains('express') ||
        RegExp(r'\b(app|router)\.(get|post|put|patch|delete)\s*\(').hasMatch(content);
  }

  Map<String, String> _resolveMountPrefixes(Map<String, String> fileContents) {
    final prefixes = <String, String>{};
    for (final entry in fileContents.entries) {
      final dir = p.dirname(entry.key);
      final content = entry.value;

      final imports = <String, String>{};
      for (final imp in _importPattern.allMatches(content)) {
        final varName = imp.group(1) ?? imp.group(3);
        final importPath = imp.group(2) ?? imp.group(4);
        if (varName != null && importPath != null && importPath.startsWith('.')) {
          imports[varName] = importPath;
        }
      }

      for (final mount in _mountPattern.allMatches(content)) {
        final prefix = mount.group(1)!;
        final routerVar = mount.group(2)!;
        final relImport = imports[routerVar];
        if (relImport == null) continue;

        final resolvedBase = p.normalize(p.join(dir, relImport));
        for (final candidateExt in ['', '.js', '.ts', '.mjs', '/index.js', '/index.ts']) {
          final target = '$resolvedBase$candidateExt';
          if (fileContents.containsKey(target)) {
            prefixes[target] = prefix;
            break;
          }
        }
      }
    }
    return prefixes;
  }

  String _sliceBalancedCall(String content, int startOffset) {
    final openParen = content.indexOf('(', startOffset);
    if (openParen == -1) return '';
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    var inTemplate = false;

    for (var i = openParen; i < content.length; i++) {
      final ch = content[i];
      final prev = i > 0 ? content[i - 1] : '';
      if (prev == '\\') continue;
      if (ch == "'" && !inDouble && !inTemplate) {
        inSingle = !inSingle;
      } else if (ch == '"' && !inSingle && !inTemplate) {
        inDouble = !inDouble;
      } else if (ch == '`' && !inSingle && !inDouble) {
        inTemplate = !inTemplate;
      } else if (!inSingle && !inDouble && !inTemplate) {
        if (ch == '(') depth++;
        if (ch == ')') {
          depth--;
          if (depth == 0) {
            return content.substring(startOffset, i + 1);
          }
        }
      }
    }
    return content.substring(startOffset);
  }

  List<ParameterSpec> _extractQueryParams(String snippet) {
    final names = <String>{};
    for (final m in RegExp(r'req\.query\.([A-Za-z_][A-Za-z0-9_]*)').allMatches(snippet)) {
      names.add(m.group(1)!);
    }
    for (final m in RegExp(r'const\s*\{([^}]+)\}\s*=\s*req\.query').allMatches(snippet)) {
      for (final raw in m.group(1)!.split(',')) {
        final name = raw.trim().split(RegExp(r'[:=]')).first.trim();
        if (name.isNotEmpty) names.add(name);
      }
    }
    return names
        .map(
          (n) => ParameterSpec(
            name: n,
            location: ParameterLocation.query,
            type: 'string',
            required: false,
            description: 'Query parameter $n',
          ),
        )
        .toList();
  }

  List<ParameterSpec> _extractBodyParams(String snippet) {
    final names = <String>{};
    for (final m in RegExp(r'req\.body\.([A-Za-z_][A-Za-z0-9_]*)').allMatches(snippet)) {
      names.add(m.group(1)!);
    }
    for (final m in RegExp(r'const\s*\{([^}]+)\}\s*=\s*req\.body').allMatches(snippet)) {
      for (final raw in m.group(1)!.split(',')) {
        final name = raw.trim().split(RegExp(r'[:=]')).first.trim();
        if (name.isNotEmpty) names.add(name);
      }
    }
    return names
        .map(
          (n) => ParameterSpec(
            name: n,
            location: ParameterLocation.body,
            type: 'string',
            required: false,
            description: 'Body field $n',
          ),
        )
        .toList();
  }

  List<String> _extractAuthHints(String snippet) {
    final hints = <String>[];
    final middlewareHeader = snippet.split('=>').first.split('function').first;
    for (final token in ['requireAuth', 'authenticate', 'verifyToken', 'isAdmin', 'authMiddleware', 'jwt']) {
      if (RegExp('\\b$token\\b', caseSensitive: false).hasMatch(middlewareHeader)) {
        hints.add(token);
      }
    }
    if (snippet.contains('req.headers.authorization') ||
        snippet.contains("req.header('authorization')")) {
      hints.add('Authorization header');
    }
    return hints.toSet().toList();
  }

  String _extractPrecedingComment(String content, int offset) {
    final prefix = content.substring(0, offset);
    final lines = prefix.split('\n');
    final commentLines = <String>[];

    for (var i = lines.length - 2; i >= 0 && i >= lines.length - 8; i--) {
      final line = lines[i].trim();
      if (line.isEmpty) {
        if (commentLines.isNotEmpty) break;
        continue;
      }
      if (line.startsWith('//')) {
        commentLines.insert(0, line.replaceFirst(RegExp(r'^//+\s*'), ''));
      } else if (line.endsWith('*/') || line.startsWith('*') || line.startsWith('/**')) {
        final cleaned = line
            .replaceAll(RegExp(r'^/\*\*?|\*/$|^\*\s?'), '')
            .trim();
        if (cleaned.isNotEmpty && !cleaned.startsWith('@')) {
          commentLines.insert(0, cleaned);
        }
        if (line.startsWith('/**') || line.startsWith('/*')) break;
      } else {
        break;
      }
    }

    return commentLines.join(' ').trim();
  }

  List<ParameterSpec> _dedupeParams(List<ParameterSpec> input) {
    final seen = <String>{};
    return input.where((p) => seen.add('${p.location.name}:${p.name}')).toList();
  }
}
