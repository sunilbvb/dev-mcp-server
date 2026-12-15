import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'capability_scanner.dart';
import 'scanner_utils.dart';

/// Scans routes across Next.js, NestJS, Go (Gin/Chi/Echo/net-http),
/// Rust (Axum/Actix), JVM Spring Boot, and Python Django/Flask.
class MultiStackRouteScanner implements CapabilityScanner {
  static final RegExp _nextExportHandler = RegExp(
    r'export\s+(?:async\s+)?function\s+(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\b',
  );

  static final RegExp _nestController = RegExp(
    r'''@Controller\s*\(\s*(?:['"]([^'"]*)['"])?\s*\)''',
  );
  static final RegExp _nestMethod = RegExp(
    r'''@(Get|Post|Put|Patch|Delete)\s*\(\s*(?:['"]([^'"]*)['"])?\s*\)''',
  );

  static final RegExp _goRoute = RegExp(
    r'''\b[A-Za-z_][A-Za-z0-9_]*\.(GET|POST|PUT|PATCH|DELETE|Get|Post|Put|Patch|Delete)\s*\(\s*"([^"]+)"''',
  );
  static final RegExp _goHandleFunc = RegExp(
    r'''\bhttp\.HandleFunc\s*\(\s*"([^"]+)"''',
  );

  static final RegExp _actixRoute = RegExp(
    r'''#\[(get|post|put|patch|delete)\(\s*"([^"]+)"\s*\)\]''',
  );
  static final RegExp _axumRoute = RegExp(
    r'''\.route\s*\(\s*"([^"]+)"\s*,\s*([^)]+)\)''',
  );

  static final RegExp _springClassMapping = RegExp(
    r'''@RequestMapping\s*\(\s*(?:value\s*=\s*)?["']([^"']+)["']''',
  );
  static final RegExp _springMethodMapping = RegExp(
    r'''@(Get|Post|Put|Patch|Delete)Mapping\s*(?:\(\s*(?:value\s*=\s*)?(?:["']([^"']*)["'])?\s*\))?''',
  );

  static final RegExp _flaskRoute = RegExp(
    r'''@[A-Za-z_][A-Za-z0-9_]*\.(route|get|post|put|patch|delete)\s*\(\s*['"]([^'"]+)['"]([^)]*)\)''',
  );
  static final RegExp _djangoPath = RegExp(
    r'''\b(?:path|re_path)\s*\(\s*['"]([^'"]*)['"]''',
  );

  @override
  String get id => 'multi_stack_routes';

  @override
  bool supports(ProjectProfile profile) {
    const supported = {
      'Next.js',
      'NestJS',
      'Node.js',
      'TypeScript',
      'Go',
      'Rust',
      'JVM',
      'Django',
      'Flask',
      'Python',
    };
    return profile.detectedStacks.any(supported.contains);
  }

  @override
  List<CapabilityOperation> scan(Directory rootDir, ProjectProfile profile) {
    final ops = <CapabilityOperation>[];

    if (profile.detectedStacks.contains('Next.js') ||
        profile.architectureHints.contains('nextjs-app-router')) {
      ops.addAll(_scanNextJs(rootDir));
    }
    if (profile.detectedStacks.contains('NestJS') ||
        profile.architectureHints.contains('nestjs-modular')) {
      ops.addAll(_scanNestJs(rootDir));
    }
    if (profile.detectedStacks.contains('Go')) {
      ops.addAll(_scanGo(rootDir));
    }
    if (profile.detectedStacks.contains('Rust')) {
      ops.addAll(_scanRust(rootDir));
    }
    if (profile.detectedStacks.contains('JVM')) {
      ops.addAll(_scanSpring(rootDir));
    }
    if (profile.detectedStacks.contains('Flask') ||
        profile.detectedStacks.contains('Django') ||
        profile.detectedStacks.contains('Python')) {
      ops.addAll(_scanPythonWeb(rootDir));
    }

    return ops;
  }

  List<CapabilityOperation> _scanNextJs(Directory rootDir) {
    final files = collectSourceFiles(
      rootDir,
      extensions: {'.ts', '.tsx', '.js', '.jsx'},
    );
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final isAppRoute =
          RegExp(r'(?:^|/)app/.+/route\.(ts|tsx|js|jsx)$').hasMatch(rel);
      final isPagesApi = RegExp(r'(?:^|/)pages/api/.+\.(ts|tsx|js|jsx)$').hasMatch(rel);
      if (!isAppRoute && !isPagesApi) continue;

      final content = _safeRead(file);
      if (isAppRoute) {
        final routePath = _nextAppPathFromFile(rel);
        for (final m in _nextExportHandler.allMatches(content)) {
          final method = m.group(1)!.toUpperCase();
          ops.add(
            _buildHttpOp(
              prefix: 'next',
              method: method,
              path: routePath,
              summary: '$method $routePath (Next.js App Router)',
              sourceFile: rel,
              sourceLine: lineNumberForOffset(content, m.start),
            ),
          );
        }
      } else {
        final routePath = _nextPagesApiPathFromFile(rel);
        ops.add(
          _buildHttpOp(
            prefix: 'next_pages',
            method: 'GET',
            path: routePath,
            summary: 'Next.js Pages API $routePath',
            sourceFile: rel,
            sourceLine: 1,
          ),
        );
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanNestJs(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.ts', '.js'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final ctrlMatch = _nestController.firstMatch(content);
      if (ctrlMatch == null) continue;

      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final base = ctrlMatch.group(1) ?? '';

      for (final m in _nestMethod.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final sub = m.group(2) ?? '';
        final fullPath = joinRoutePaths(base, sub);
        ops.add(
          _buildHttpOp(
            prefix: 'nest',
            method: method,
            path: fullPath,
            summary: '$method $fullPath (NestJS)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanGo(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.go'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      for (final m in _goRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'go',
            method: method,
            path: path,
            summary: '$method $path (Go)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _goHandleFunc.allMatches(content)) {
        final path = normalizeRoutePath(m.group(1)!);
        ops.add(
          _buildHttpOp(
            prefix: 'go_http',
            method: 'GET',
            path: path,
            summary: 'GET $path (net/http)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanRust(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.rs'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      for (final m in _actixRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'actix',
            method: method,
            path: path,
            summary: '$method $path (Actix)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _axumRoute.allMatches(content)) {
        final path = normalizeRoutePath(m.group(1)!);
        final chain = m.group(2)!;
        final methods = ['get', 'post', 'put', 'patch', 'delete']
            .where((verb) => RegExp('\\b$verb\\s*\\(').hasMatch(chain))
            .map((v) => v.toUpperCase())
            .toList();
        for (final method in (methods.isEmpty ? ['GET'] : methods)) {
          ops.add(
            _buildHttpOp(
              prefix: 'axum',
              method: method,
              path: path,
              summary: '$method $path (Axum)',
              sourceFile: rel,
              sourceLine: lineNumberForOffset(content, m.start),
            ),
          );
        }
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanSpring(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.java', '.kt'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      if (!content.contains('@RestController') &&
          !content.contains('@Controller')) {
        continue;
      }
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final classPrefix = _springClassMapping.firstMatch(content)?.group(1) ?? '';

      for (final m in _springMethodMapping.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final subPath = m.group(2) ?? '';
        final fullPath = joinRoutePaths(classPrefix, subPath);
        ops.add(
          _buildHttpOp(
            prefix: 'spring',
            method: method,
            path: fullPath,
            summary: '$method $fullPath (Spring Boot)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanPythonWeb(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.py'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      if (content.contains('flask') || content.contains('Blueprint')) {
        for (final m in _flaskRoute.allMatches(content)) {
          final decorator = m.group(1)!.toLowerCase();
          final path = normalizeRoutePath(m.group(2)!);
          final args = m.group(3) ?? '';
          final methods = <String>[];
          if (decorator != 'route') {
            methods.add(decorator.toUpperCase());
          } else {
            final methodList =
                RegExp(r'methods\s*=\s*\[([^\]]+)\]').firstMatch(args);
            if (methodList != null) {
              for (final verb in RegExp(r'''['"]([A-Za-z]+)['"]''')
                  .allMatches(methodList.group(1)!)) {
                methods.add(verb.group(1)!.toUpperCase());
              }
            }
          }
          for (final method in (methods.isEmpty ? ['GET'] : methods)) {
            ops.add(
              _buildHttpOp(
                prefix: 'flask',
                method: method,
                path: path,
                summary: '$method $path (Flask)',
                sourceFile: rel,
                sourceLine: lineNumberForOffset(content, m.start),
              ),
            );
          }
        }
      }

      if (p.basename(file.path) == 'urls.py' &&
          (content.contains('django.urls') || content.contains('urlpatterns'))) {
        for (final m in _djangoPath.allMatches(content)) {
          final raw = m.group(1)!.replaceAllMapped(
            RegExp(r'<(?:\w+:)?([A-Za-z_][A-Za-z0-9_]*)>'),
            (match) => ':${match.group(1)}',
          );
          final path = normalizeRoutePath(raw);
          ops.add(
            _buildHttpOp(
              prefix: 'django',
              method: 'GET',
              path: path,
              summary: 'Django URL $path',
              sourceFile: rel,
              sourceLine: lineNumberForOffset(content, m.start),
            ),
          );
        }
      }
    }
    return ops;
  }

  CapabilityOperation _buildHttpOp({
    required String prefix,
    required String method,
    required String path,
    required String summary,
    required String sourceFile,
    required int sourceLine,
  }) {
    final params = extractPathParams(path);
    final toolName = buildToolName(method, path);
    final id = '${prefix}_${method.toLowerCase()}_${toSnakeCase(path)}';
    return CapabilityOperation(
      id: id,
      toolName: toolName,
      method: method,
      path: path,
      summary: summary,
      description: summary,
      safety: OperationSafety.write,
      enabled: false,
      requiresConfirmation: false,
      source: OperationSource.frameworkRoute,
      parameters: params,
      sourceFile: sourceFile,
      sourceLine: sourceLine,
      fingerprint: computeOperationFingerprint(
        method: method,
        path: path,
        parameters: params,
      ),
    );
  }

  String _nextAppPathFromFile(String relPath) {
    final idx = relPath.indexOf('app/');
    var sub = idx == -1 ? relPath : relPath.substring(idx + 3);
    sub = sub.replaceFirst(RegExp(r'/route\.(ts|tsx|js|jsx)$'), '');
    sub = sub.replaceAllMapped(
      RegExp(r'\[\.\.\.([A-Za-z0-9_]+)\]'),
      (m) => ':${m.group(1)}',
    );
    sub = sub.replaceAllMapped(
      RegExp(r'\[([A-Za-z0-9_]+)\]'),
      (m) => ':${m.group(1)}',
    );
    return normalizeRoutePath(sub.isEmpty ? '/' : sub);
  }

  String _nextPagesApiPathFromFile(String relPath) {
    final idx = relPath.indexOf('pages/');
    var sub = idx == -1 ? relPath : relPath.substring(idx + 5);
    sub = sub
        .replaceFirst(RegExp(r'\.(ts|tsx|js|jsx)$'), '')
        .replaceFirst(RegExp(r'/index$'), '');
    sub = sub.replaceAllMapped(
      RegExp(r'\[([A-Za-z0-9_]+)\]'),
      (m) => ':${m.group(1)}',
    );
    return normalizeRoutePath(sub);
  }

  String _safeRead(File f) {
    try {
      return f.readAsStringSync();
    } catch (_) {
      return '';
    }
  }
}
