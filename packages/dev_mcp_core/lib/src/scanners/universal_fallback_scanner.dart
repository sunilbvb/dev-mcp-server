import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'capability_scanner.dart';
import 'scanner_utils.dart';

/// Discovers MCP capabilities across unsupported frameworks, non-standard
/// script layouts, GraphQL/Protobuf contracts, and completely undocumented codebases.
class UniversalFallbackScanner implements CapabilityScanner {
  static final RegExp _nodeAltRoute = RegExp(
    r'''\b(?:fastify|hono|koa|server|app|router)\.(get|post|put|patch|delete|head|options)\s*\(\s*['"]([^'"]+)['"]''',
    caseSensitive: false,
  );

  static final RegExp _rubyRoute = RegExp(
    r'''^\s*(get|post|put|patch|delete)\s+['"]([^'"]+)['"]''',
    multiLine: true,
  );
  static final RegExp _rubyResources = RegExp(
    r'''^\s*resources\s+:([A-Za-z_][A-Za-z0-9_]*)''',
    multiLine: true,
  );

  static final RegExp _phpLaravelRoute = RegExp(
    r'''Route::(get|post|put|patch|delete)\s*\(\s*['"]([^'"]+)['"]''',
    caseSensitive: false,
  );
  static final RegExp _phpLaravelResource = RegExp(
    r'''Route::(?:apiResource|resource)\s*\(\s*['"]([^'"]+)['"]''',
  );
  static final RegExp _phpSlimRoute = RegExp(
    r'''\$app->(get|post|put|patch|delete)\s*\(\s*['"]([^'"]+)['"]''',
    caseSensitive: false,
  );
  static final RegExp _phpSymfonyAttr = RegExp(
    r'''#\[Route\(\s*['"]([^'"]+)['"](?:[^\]]*methods:\s*\[([^\]]+)\])?''',
  );

  static final RegExp _dotnetMinimalRoute = RegExp(
    r'''\.Map(Get|Post|Put|Patch|Delete)\s*\(\s*"([^"]+)"''',
  );
  static final RegExp _dotnetClassRoute = RegExp(
    r'''\[Route\(\s*"([^"]+)"\s*\)\]''',
  );
  static final RegExp _dotnetActionAttr = RegExp(
    r'''\[Http(Get|Post|Put|Patch|Delete)(?:\(\s*"([^"]*)"\s*\))?\]''',
  );

  static final RegExp _elixirRoute = RegExp(
    r'''^\s*(get|post|put|patch|delete)\s+"([^"]+)"''',
    multiLine: true,
  );
  static final RegExp _elixirResources = RegExp(
    r'''^\s*resources\s+"([^"]+)"''',
    multiLine: true,
  );

  static final RegExp _graphqlBlock = RegExp(
    r'''type\s+(Query|Mutation)\s*\{([^}]*)\}''',
    multiLine: true,
    dotAll: true,
  );
  static final RegExp _graphqlField = RegExp(
    r'''^\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(([^)]*)\))?\s*:''',
    multiLine: true,
  );

  static final RegExp _protoService = RegExp(
    r'''service\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]*)\}''',
    multiLine: true,
    dotAll: true,
  );
  static final RegExp _protoRpc = RegExp(
    r'''rpc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*(?:stream\s+)?([A-Za-z0-9_.]+)\s*\)\s*returns\s*\(\s*(?:stream\s+)?([A-Za-z0-9_.]+)\s*\)''',
  );

  static final RegExp _justRecipe = RegExp(
    r'''^([a-zA-Z][a-zA-Z0-9_-]*)(?:\s+([^:\n]*))?:(?!=)''',
    multiLine: true,
  );

  static final RegExp _pyArgparsePattern = RegExp(
    r'''add_argument\s*\(\s*['"](--?[A-Za-z0-9_-]+)['"]''',
  );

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
    '.cache',
    '.run',
    '.pytest_cache',
    '.mypy_cache',
    '.ruff_cache',
    '.turbo',
    '.gradle',
    '.pub-cache',
    'coverage',
    'Pods',
  };

  static Set<String> _loadGitignorePatterns(Directory rootDir) {
    final patterns = <String>{};
    final gi = File(p.join(rootDir.path, '.gitignore'));
    if (!gi.existsSync()) return patterns;
    try {
      for (final raw in gi.readAsLinesSync()) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith('#') || line.startsWith('!')) continue;
        final cleaned = line.replaceAll('\\', '/').replaceFirst(RegExp(r'^/'), '').replaceAll(RegExp(r'/$'), '');
        if (cleaned.isNotEmpty) patterns.add(cleaned);
      }
    } catch (_) {}
    return patterns;
  }

  static bool _isGitignored(String relPath, Set<String> patterns) {
    if (patterns.isEmpty) return false;
    final norm = relPath.replaceAll('\\', '/');
    for (final pat in patterns) {
      if (pat.contains('*')) {
        final reStr = '^${RegExp.escape(pat).replaceAll(r'\*\*', '.*').replaceAll(r'\*', '[^/]*')}\$';
        if (RegExp(reStr).hasMatch(norm)) return true;
        final base = p.basename(norm);
        final baseReStr = '^${RegExp.escape(pat).replaceAll(r'\*', '.*')}\$';
        if (!pat.contains('/') && RegExp(baseReStr).hasMatch(base)) return true;
      } else {
        if (norm == pat || norm.startsWith('$pat/') || p.basename(norm) == pat) return true;
      }
    }
    return false;
  }

  @override
  String get id => 'universal_fallback';

  @override
  bool supports(ProjectProfile profile) => true;

  @override
  List<CapabilityOperation> scan(Directory rootDir, ProjectProfile profile) {
    final ops = <CapabilityOperation>[];

    // 1. Unsupported Node web frameworks (Fastify, Hono, Koa)
    if (profile.detectedStacks.contains('Fastify') ||
        profile.detectedStacks.contains('Hono') ||
        profile.detectedStacks.contains('Koa')) {
      ops.addAll(_scanNodeAltRoutes(rootDir));
    }

    // 2. Ruby (Rails / Sinatra)
    if (profile.detectedStacks.contains('Ruby') ||
        profile.detectedStacks.contains('Ruby/Rails')) {
      ops.addAll(_scanRubyRoutes(rootDir));
    }

    // 3. PHP (Laravel / Symfony / Slim / composer scripts)
    if (profile.detectedStacks.contains('PHP') ||
        profile.detectedStacks.contains('PHP/Laravel')) {
      ops.addAll(_scanPhpRoutesAndScripts(rootDir));
    }

    // 4. C# / ASP.NET Core
    if (profile.detectedStacks.contains('C#/.NET') ||
        profile.detectedStacks.contains('ASP.NET')) {
      ops.addAll(_scanDotNetRoutes(rootDir));
    }

    // 5. Elixir / Phoenix
    if (profile.detectedStacks.contains('Elixir') ||
        profile.detectedStacks.contains('Phoenix')) {
      ops.addAll(_scanElixirRoutes(rootDir));
    }

    // 6. GraphQL SDL & gRPC Protobuf
    ops.addAll(_scanGraphQl(rootDir));
    ops.addAll(_scanProtobuf(rootDir));

    // 7. Non-standard task runners, shell scripts, compose, & standalone Python CLIs
    ops.addAll(_scanExtraScripts(rootDir));

    return ops;
  }

  /// Synthesizes guaranteed read-only inspection tools when a non-empty codebase
  /// has zero capabilities discovered by any scanner (completely unstandardized).
  List<CapabilityOperation> synthesizeBaselineOperations(
    Directory rootDir,
    ProjectProfile profile,
  ) {
    final snapshot = collectSafeRepoOverview(rootDir);
    final files = snapshot['files'] as List<String>;
    if (files.isEmpty) return const [];

    final docs = snapshot['docs'] as List<Map<String, String>>;
    final overviewPayload = {
      'projectName': p.basename(rootDir.path),
      'detectedStacks': profile.detectedStacks,
      'architectureHints': profile.architectureHints,
      'fileCount': files.length,
      'languageBreakdown': snapshot['extensions'],
      'entrypoints': snapshot['entrypoints'],
      'configFiles': snapshot['configFiles'],
      'readinessNotes': profile.readinessNotes,
    };

    final ops = <CapabilityOperation>[
      CapabilityOperation(
        id: 'inspect_project_overview',
        toolName: 'inspect_project_overview',
        method: 'INSPECT',
        path: 'inspect://project/overview',
        summary: 'Inspect detected languages, entrypoints, and configs',
        description:
            'Returns a secret-safe architectural overview of this codebase (languages, entrypoints, configs, and stack hints).',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'INSPECT',
          path: 'inspect://project/overview',
          parameters: const [],
        ),
        metadata: {'inspectPayload': overviewPayload},
      ),
      CapabilityOperation(
        id: 'inspect_repo_map',
        toolName: 'inspect_repo_map',
        method: 'INSPECT',
        path: 'inspect://project/repo-map',
        summary: 'List secret-safe repository files and directories',
        description:
            'Returns a curated, secret-safe file map of the repository (excluding .env, keys, and vendor directories).',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'INSPECT',
          path: 'inspect://project/repo-map',
          parameters: const [],
        ),
        metadata: {
          'inspectPayload': {
            'totalFiles': files.length,
            'files': files,
          },
        },
      ),
    ];

    if (docs.isNotEmpty) {
      ops.add(
        CapabilityOperation(
          id: 'inspect_project_docs',
          toolName: 'inspect_project_docs',
          method: 'INSPECT',
          path: 'inspect://project/docs',
          summary: 'Read discovered README and documentation excerpts',
          description:
              'Returns summarized excerpts from README and documentation files found in the repository.',
          safety: OperationSafety.readOnly,
          enabled: true,
          requiresConfirmation: false,
          source: OperationSource.workspace,
          sourceFile: docs.first['path'] ?? '.',
          sourceLine: 1,
          fingerprint: computeOperationFingerprint(
            method: 'INSPECT',
            path: 'inspect://project/docs',
            parameters: const [],
          ),
          metadata: {'inspectPayload': {'documents': docs}},
        ),
      );
    }

    return ops;
  }

  /// Collects a secret-safe overview of files, language histogram, docs, and entrypoints.
  static Map<String, dynamic> collectSafeRepoOverview(Directory rootDir) {
    final files = <String>[];
    final extCounts = <String, int>{};
    final entrypoints = <String>[];
    final configFiles = <String>[];
    final docs = <Map<String, String>>[];
    final gitignorePatterns = _loadGitignorePatterns(rootDir);

    void visit(Directory dir, int depth) {
      if (depth > 5 || files.length >= 250) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      entries.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in entries) {
        final name = p.basename(entity.path);
        final rel =
            p.relative(entity.path, from: rootDir.path).replaceAll('\\', '/');
        if (entity is Directory) {
          if (_ignoredDirs.contains(name) || _isGitignored(rel, gitignorePatterns)) {
            continue;
          }
          visit(entity, depth + 1);
        } else if (entity is File) {
          if (_isSecretFileName(name) || _isGitignored(rel, gitignorePatterns)) {
            continue;
          }
          files.add(rel);

          final ext = p.extension(name).toLowerCase();
          final key = ext.isEmpty ? name.toLowerCase() : ext;
          extCounts[key] = (extCounts[key] ?? 0) + 1;

          final lower = name.toLowerCase();
          if (_looksLikeEntrypoint(lower)) {
            entrypoints.add(rel);
          }
          if (_looksLikeConfig(lower)) {
            configFiles.add(rel);
          }
          if (docs.length < 5 &&
              (lower.startsWith('readme') ||
                  (ext == '.md' && rel.toLowerCase().startsWith('docs/')))) {
            try {
              var text = entity.readAsStringSync().trim();
              if (text.length > 2000) {
                text = '${text.substring(0, 2000)}\n... [truncated]';
              }
              if (text.isNotEmpty) {
                docs.add({'path': rel, 'excerpt': text});
              }
            } catch (_) {}
          }
        }
      }
    }

    visit(rootDir, 0);

    return {
      'files': files,
      'extensions': extCounts,
      'entrypoints': entrypoints,
      'configFiles': configFiles,
      'docs': docs,
    };
  }

  List<CapabilityOperation> _scanNodeAltRoutes(Directory rootDir) {
    final files = collectSourceFiles(
      rootDir,
      extensions: {'.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs'},
    );
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      if (!content.contains('fastify') &&
          !content.contains('Hono') &&
          !content.contains('hono') &&
          !content.contains('koa')) {
        continue;
      }
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      for (final m in _nodeAltRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'node_alt',
            method: method,
            path: path,
            summary: '$method $path',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanRubyRoutes(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.rb'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final isRoutesFile = rel.endsWith('routes.rb') ||
          content.contains('Sinatra') ||
          content.contains('Rails.application.routes');
      if (!isRoutesFile) continue;

      for (final m in _rubyRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'ruby',
            method: method,
            path: path,
            summary: '$method $path (Ruby)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _rubyResources.allMatches(content)) {
        final resource = m.group(1)!;
        final line = lineNumberForOffset(content, m.start);
        ops.addAll(_expandRestResource('ruby_res', resource, rel, line));
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanPhpRoutesAndScripts(Directory rootDir) {
    final ops = <CapabilityOperation>[];
    final phpFiles = collectSourceFiles(rootDir, extensions: {'.php'});

    for (final file in phpFiles) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      for (final m in _phpLaravelRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'php',
            method: method,
            path: path,
            summary: '$method $path (Laravel)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _phpLaravelResource.allMatches(content)) {
        final resource = m.group(1)!;
        final line = lineNumberForOffset(content, m.start);
        ops.addAll(_expandRestResource('php_res', resource, rel, line));
      }

      for (final m in _phpSlimRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'php_slim',
            method: method,
            path: path,
            summary: '$method $path (PHP Slim)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _phpSymfonyAttr.allMatches(content)) {
        final path = normalizeRoutePath(m.group(1)!);
        final rawMethods = m.group(2) ?? 'GET';
        final methods = RegExp(r'''['"]([A-Za-z]+)['"]''')
            .allMatches(rawMethods)
            .map((e) => e.group(1)!.toUpperCase())
            .toList();
        for (final method in (methods.isEmpty ? ['GET'] : methods)) {
          ops.add(
            _buildHttpOp(
              prefix: 'php_symfony',
              method: method,
              path: path,
              summary: '$method $path (Symfony)',
              sourceFile: rel,
              sourceLine: lineNumberForOffset(content, m.start),
            ),
          );
        }
      }
    }

    final composerFile = File(p.join(rootDir.path, 'composer.json'));
    if (composerFile.existsSync()) {
      try {
        final decoded = jsonDecode(composerFile.readAsStringSync());
        if (decoded is Map && decoded['scripts'] is Map) {
          final scripts = Map<String, dynamic>.from(decoded['scripts'] as Map);
          for (final entry in scripts.entries) {
            final name = entry.key;
            ops.add(
              _buildCliOp(
                id: 'cli_composer_${toSnakeCase(name)}',
                toolName: 'run_composer_${toSnakeCase(name)}',
                path: 'cli://composer/$name',
                summary: 'Run composer script "$name"',
                description: 'Executes composer run-script $name',
                executable: 'composer',
                baseArgs: ['run-script', name],
                sourceFile: 'composer.json',
                sourceLine: 1,
              ),
            );
          }
        }
      } catch (_) {}
    }

    return ops;
  }

  List<CapabilityOperation> _scanDotNetRoutes(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.cs'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      for (final m in _dotnetMinimalRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'dotnet',
            method: method,
            path: path,
            summary: '$method $path (ASP.NET Minimal API)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      final classRouteMatch = _dotnetClassRoute.firstMatch(content);
      final classPrefix = classRouteMatch != null
          ? classRouteMatch
              .group(1)!
              .replaceAll('[controller]', _inferControllerName(rel))
          : '';
      for (final m in _dotnetActionAttr.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final sub = m.group(2) ?? '';
        final fullPath = joinRoutePaths(classPrefix, sub);
        ops.add(
          _buildHttpOp(
            prefix: 'dotnet_ctrl',
            method: method,
            path: fullPath,
            summary: '$method $fullPath (ASP.NET Controller)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }
    }

    return ops;
  }

  List<CapabilityOperation> _scanElixirRoutes(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.ex', '.exs'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      if (!rel.contains('router') && !content.contains('Phoenix.Router')) {
        continue;
      }

      for (final m in _elixirRoute.allMatches(content)) {
        final method = m.group(1)!.toUpperCase();
        final path = normalizeRoutePath(m.group(2)!);
        ops.add(
          _buildHttpOp(
            prefix: 'elixir',
            method: method,
            path: path,
            summary: '$method $path (Phoenix)',
            sourceFile: rel,
            sourceLine: lineNumberForOffset(content, m.start),
          ),
        );
      }

      for (final m in _elixirResources.allMatches(content)) {
        final resource = m.group(1)!;
        final line = lineNumberForOffset(content, m.start);
        ops.addAll(_expandRestResource('elixir_res', resource, rel, line));
      }
    }

    return ops;
  }

  List<CapabilityOperation> _scanGraphQl(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.graphql', '.gql'});
    if (files.isEmpty) return const [];

    final ops = <CapabilityOperation>[];
    final queries = <String>[];
    final mutations = <String>[];

    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');

      for (final block in _graphqlBlock.allMatches(content)) {
        final kind = block.group(1)!;
        final body = block.group(2) ?? '';
        for (final field in _graphqlField.allMatches(body)) {
          final fieldName = field.group(1)!;
          if (kind == 'Query') {
            queries.add(fieldName);
          } else {
            mutations.add(fieldName);
          }
          final params = _parseGraphQlArgs(field.group(2) ?? '');
          final opPath = '/graphql#$fieldName';
          ops.add(
            CapabilityOperation(
              id: 'gql_${kind.toLowerCase()}_${toSnakeCase(fieldName)}',
              toolName: 'graphql_${toSnakeCase(fieldName)}',
              method: 'POST',
              path: opPath,
              summary: 'GraphQL $kind.$fieldName',
              description: 'Execute GraphQL $kind "$fieldName" against /graphql',
              safety: kind == 'Query' ? OperationSafety.readOnly : OperationSafety.write,
              enabled: false,
              requiresConfirmation: false,
              source: OperationSource.frameworkRoute,
              parameters: [
                const ParameterSpec(
                  name: 'query',
                  location: ParameterLocation.body,
                  type: 'string',
                  required: true,
                  description: 'GraphQL operation document',
                ),
                ...params,
              ],
              sourceFile: rel,
              sourceLine: lineNumberForOffset(content, block.start),
              fingerprint: computeOperationFingerprint(
                method: 'POST',
                path: opPath,
                parameters: params,
              ),
            ),
          );
        }
      }
    }

    if (queries.isNotEmpty || mutations.isNotEmpty) {
      ops.add(
        CapabilityOperation(
          id: 'inspect_graphql_schema',
          toolName: 'graphql_list_operations',
          method: 'INSPECT',
          path: 'inspect://graphql/schema',
          summary: 'List GraphQL Queries and Mutations',
          description: 'Returns all Query and Mutation fields parsed from .graphql/.gql schemas.',
          safety: OperationSafety.readOnly,
          enabled: true,
          requiresConfirmation: false,
          source: OperationSource.frameworkRoute,
          sourceFile: p.relative(files.first.path, from: rootDir.path),
          sourceLine: 1,
          fingerprint: computeOperationFingerprint(
            method: 'INSPECT',
            path: 'inspect://graphql/schema',
            parameters: const [],
          ),
          metadata: {
            'inspectPayload': {
              'queries': queries,
              'mutations': mutations,
            },
          },
        ),
      );
    }

    return ops;
  }

  List<CapabilityOperation> _scanProtobuf(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.proto'});
    if (files.isEmpty) return const [];

    final services = <Map<String, dynamic>>[];
    for (final file in files) {
      final content = _safeRead(file);
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      for (final svc in _protoService.allMatches(content)) {
        final svcName = svc.group(1)!;
        final body = svc.group(2) ?? '';
        final rpcs = _protoRpc
            .allMatches(body)
            .map((r) => {
                  'name': r.group(1),
                  'request': r.group(2),
                  'response': r.group(3),
                })
            .toList();
        services.add({
          'service': svcName,
          'file': rel,
          'rpcs': rpcs,
        });
      }
    }

    if (services.isEmpty) return const [];
    final ops = <CapabilityOperation>[
      CapabilityOperation(
        id: 'inspect_grpc_services',
        toolName: 'grpc_list_services',
        method: 'INSPECT',
        path: 'inspect://grpc/services',
        summary: 'List gRPC services and RPC methods',
        description: 'Inspects services and RPC signatures from .proto definitions.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.frameworkRoute,
        sourceFile: services.first['file'] as String,
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'INSPECT',
          path: 'inspect://grpc/services',
          parameters: const [],
        ),
        metadata: {'inspectPayload': {'services': services}},
      ),
    ];

    for (final svc in services) {
      final svcName = svc['service'] as String;
      final file = svc['file'] as String;
      final rpcs = (svc['rpcs'] as List<dynamic>).cast<Map<String, dynamic>>();
      for (final rpc in rpcs) {
        final rpcName = rpc['name']?.toString() ?? '';
        if (rpcName.isEmpty) continue;
        final toolName = 'grpc_${toSnakeCase(svcName)}_${toSnakeCase(rpcName)}';
        final rpcPath = 'grpc://$svcName/$rpcName';
        const params = [
          ParameterSpec(
            name: 'payload',
            location: ParameterLocation.body,
            type: 'object',
            required: false,
            description: 'JSON request body passed to grpcurl -d',
          ),
          ParameterSpec(
            name: 'target',
            location: ParameterLocation.query,
            type: 'string',
            required: false,
            description: 'Optional host:port (defaults to GRPC_TARGET or localhost:50051)',
          ),
        ];
        ops.add(
          CapabilityOperation(
            id: 'grpc_${toSnakeCase(svcName)}_${toSnakeCase(rpcName)}',
            toolName: toolName,
            method: 'GRPC',
            path: rpcPath,
            summary: 'Call gRPC $svcName/$rpcName',
            description:
                'Invokes $svcName/$rpcName (${rpc['request']} -> ${rpc['response']}) via grpcurl.',
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.frameworkRoute,
            parameters: params,
            sourceFile: file,
            sourceLine: 1,
            fingerprint: computeOperationFingerprint(
              method: 'GRPC',
              path: rpcPath,
              parameters: params,
            ),
            metadata: {
              'service': svcName,
              'rpc': rpcName,
              'requestType': rpc['request'],
              'responseType': rpc['response'],
            },
          ),
        );
      }
    }

    return ops;
  }

  List<CapabilityOperation> _scanExtraScripts(Directory rootDir) {
    final ops = <CapabilityOperation>[];

    // 1. justfile recipes
    for (final name in ['justfile', 'Justfile']) {
      final justFile = File(p.join(rootDir.path, name));
      if (justFile.existsSync()) {
        final content = _safeRead(justFile);
        for (final m in _justRecipe.allMatches(content)) {
          final recipe = m.group(1)!;
          if (recipe == 'alias' || recipe == 'set' || recipe == 'export') {
            continue;
          }
          ops.add(
            _buildCliOp(
              id: 'cli_just_${toSnakeCase(recipe)}',
              toolName: 'run_just_${toSnakeCase(recipe)}',
              path: 'cli://just/$recipe',
              summary: 'Run just recipe "$recipe"',
              description: 'Executes just $recipe',
              executable: 'just',
              baseArgs: [recipe],
              sourceFile: name,
              sourceLine: lineNumberForOffset(content, m.start),
            ),
          );
        }
      }
    }

    // 2. Taskfile.yml / Taskfile.yaml
    for (final name in ['Taskfile.yml', 'Taskfile.yaml']) {
      final taskFile = File(p.join(rootDir.path, name));
      if (taskFile.existsSync()) {
        try {
          final parsed = loadYaml(taskFile.readAsStringSync());
          if (parsed is YamlMap && parsed['tasks'] is YamlMap) {
            final tasks = parsed['tasks'] as YamlMap;
            for (final key in tasks.keys) {
              final taskName = key.toString();
              final taskVal = tasks[key];
              final desc = (taskVal is YamlMap && taskVal['desc'] != null)
                  ? taskVal['desc'].toString()
                  : 'Run Taskfile task "$taskName"';
              ops.add(
                _buildCliOp(
                  id: 'cli_task_${toSnakeCase(taskName)}',
                  toolName: 'run_task_${toSnakeCase(taskName)}',
                  path: 'cli://task/$taskName',
                  summary: desc,
                  description: '$desc (task $taskName)',
                  executable: 'task',
                  baseArgs: [taskName],
                  sourceFile: name,
                  sourceLine: 1,
                ),
              );
            }
          }
        } catch (_) {}
      }
    }

    // 3. Shell scripts (*.sh) in root, scripts/, or bin/
    final shFiles = collectSourceFiles(rootDir, extensions: {'.sh'});
    for (final file in shFiles) {
      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final segments = rel.split('/');
      if (segments.length > 2 &&
          segments.first != 'scripts' &&
          segments.first != 'bin' &&
          segments.first != 'tools') {
        continue;
      }
      final stem = p.basenameWithoutExtension(file.path);
      final toolName = 'run_script_${toSnakeCase(stem)}';
      ops.add(
        _buildCliOp(
          id: 'cli_sh_${toSnakeCase(rel)}',
          toolName: toolName,
          path: 'cli://shell/$rel',
          summary: 'Run shell script $rel',
          description: 'Executes bash $rel',
          executable: 'bash',
          baseArgs: [rel],
          sourceFile: rel,
          sourceLine: 1,
          extraParams: const [
            ParameterSpec(
              name: 'extra_args',
              location: ParameterLocation.query,
              type: 'string',
              required: false,
              description: 'Optional arguments passed to the script',
            ),
          ],
        ),
      );
    }

    // 4. Standalone Python argparse scripts without click/typer
    final pyFiles = collectSourceFiles(rootDir, extensions: {'.py'});
    for (final file in pyFiles) {
      final content = _safeRead(file);
      if (content.contains('click') || content.contains('typer')) continue;
      if (!content.contains('argparse') &&
          !content.contains("__name__ == '__main__'") &&
          !content.contains('__name__ == "__main__"')) {
        continue;
      }
      // Skip obvious web server entrypoints already scanned as frameworks
      if (content.contains('FastAPI(') || content.contains('Flask(')) continue;

      final rel = p.relative(file.path, from: rootDir.path).replaceAll('\\', '/');
      final stem = p.basenameWithoutExtension(file.path);
      final args = _pyArgparsePattern
          .allMatches(content)
          .map((m) => m.group(1)!.replaceFirst(RegExp(r'^--+'), ''))
          .where((n) => n.isNotEmpty)
          .toSet()
          .map(
            (n) => ParameterSpec(
              name: toSnakeCase(n),
              location: ParameterLocation.query,
              type: 'string',
              required: false,
              description: 'CLI option --$n',
            ),
          )
          .toList();

      ops.add(
        _buildCliOp(
          id: 'cli_py_script_${toSnakeCase(rel)}',
          toolName: 'run_py_${toSnakeCase(stem)}',
          path: 'cli://python-script/$rel',
          summary: 'Run Python script $rel',
          description: 'Executes python3 $rel',
          executable: 'python3',
          baseArgs: [rel],
          sourceFile: rel,
          sourceLine: 1,
          extraParams: args,
        ),
      );
    }

    // 5. Docker Compose services inspection
    for (final name in [
      'docker-compose.yml',
      'docker-compose.yaml',
      'compose.yml',
      'compose.yaml',
    ]) {
      final composeFile = File(p.join(rootDir.path, name));
      if (composeFile.existsSync()) {
        try {
          final parsed = loadYaml(composeFile.readAsStringSync());
          if (parsed is YamlMap && parsed['services'] is YamlMap) {
            final svcMap = parsed['services'] as YamlMap;
            final services = <String, dynamic>{};
            for (final entry in svcMap.entries) {
              final svcName = entry.key.toString();
              final val = entry.value;
              services[svcName] = {
                if (val is YamlMap && val['image'] != null)
                  'image': val['image'].toString(),
                if (val is YamlMap && val['ports'] is YamlList)
                  'ports': (val['ports'] as YamlList).map((e) => e.toString()).toList(),
              };
            }
            if (services.isNotEmpty) {
              ops.add(
                CapabilityOperation(
                  id: 'inspect_compose_services',
                  toolName: 'docker_list_services',
                  method: 'INSPECT',
                  path: 'inspect://docker/compose',
                  summary: 'List Docker Compose services',
                  description:
                      'Inspects services and exposed ports declared in $name.',
                  safety: OperationSafety.readOnly,
                  enabled: true,
                  requiresConfirmation: false,
                  source: OperationSource.workspace,
                  sourceFile: name,
                  sourceLine: 1,
                  fingerprint: computeOperationFingerprint(
                    method: 'INSPECT',
                    path: 'inspect://docker/compose',
                    parameters: const [],
                  ),
                  metadata: {'inspectPayload': {'file': name, 'services': services}},
                ),
              );
            }
          }
        } catch (_) {}
      }
    }

    return ops;
  }

  List<CapabilityOperation> _expandRestResource(
    String prefix,
    String resourceName,
    String relPath,
    int line,
  ) {
    final clean = resourceName.replaceAll(RegExp(r'^/+'), '');
    final basePath = '/$clean';
    final itemPath = '/$clean/:id';
    return [
      _buildHttpOp(
        prefix: prefix,
        method: 'GET',
        path: basePath,
        summary: 'List $clean',
        sourceFile: relPath,
        sourceLine: line,
      ),
      _buildHttpOp(
        prefix: prefix,
        method: 'POST',
        path: basePath,
        summary: 'Create $clean',
        sourceFile: relPath,
        sourceLine: line,
      ),
      _buildHttpOp(
        prefix: prefix,
        method: 'GET',
        path: itemPath,
        summary: 'Get $clean by id',
        sourceFile: relPath,
        sourceLine: line,
      ),
      _buildHttpOp(
        prefix: prefix,
        method: 'PATCH',
        path: itemPath,
        summary: 'Update $clean by id',
        sourceFile: relPath,
        sourceLine: line,
      ),
      _buildHttpOp(
        prefix: prefix,
        method: 'DELETE',
        path: itemPath,
        summary: 'Delete $clean by id',
        sourceFile: relPath,
        sourceLine: line,
      ),
    ];
  }

  List<ParameterSpec> _parseGraphQlArgs(String rawArgs) {
    if (rawArgs.trim().isEmpty) return const [];
    final params = <ParameterSpec>[];
    for (final part in rawArgs.split(',')) {
      final seg = part.trim().split(':');
      if (seg.length != 2) continue;
      final name = seg[0].trim();
      final typeRaw = seg[1].trim();
      if (name.isEmpty) continue;
      final required = typeRaw.endsWith('!');
      final cleanType = typeRaw.replaceAll(RegExp(r'[!\[\]]'), '').toLowerCase();
      final jsonType = switch (cleanType) {
        'int' => 'integer',
        'float' => 'number',
        'boolean' => 'boolean',
        _ => 'string',
      };
      params.add(
        ParameterSpec(
          name: name,
          location: ParameterLocation.body,
          type: jsonType,
          required: required,
          description: 'GraphQL argument $name ($typeRaw)',
        ),
      );
    }
    return params;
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
    return CapabilityOperation(
      id: '${prefix}_${method.toLowerCase()}_$toolName',
      toolName: toolName,
      method: method,
      path: path,
      summary: summary,
      description: summary,
      safety: method == 'GET'
          ? OperationSafety.readOnly
          : (method == 'DELETE' ? OperationSafety.destructive : OperationSafety.write),
      enabled: method == 'GET',
      requiresConfirmation: method == 'DELETE',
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

  CapabilityOperation _buildCliOp({
    required String id,
    required String toolName,
    required String path,
    required String summary,
    required String description,
    required String executable,
    required List<String> baseArgs,
    required String sourceFile,
    required int sourceLine,
    List<ParameterSpec> extraParams = const [],
  }) {
    return CapabilityOperation(
      id: id,
      toolName: toolName,
      method: 'CLI',
      path: path,
      summary: summary,
      description: description,
      safety: OperationSafety.write,
      enabled: false,
      requiresConfirmation: false,
      source: OperationSource.cli,
      parameters: extraParams,
      sourceFile: sourceFile,
      sourceLine: sourceLine,
      fingerprint: computeOperationFingerprint(
        method: 'CLI',
        path: path,
        parameters: extraParams,
      ),
      metadata: {
        'executable': executable,
        'baseArgs': baseArgs,
      },
    );
  }

  String _inferControllerName(String relPath) {
    final base = p.basenameWithoutExtension(relPath);
    return base
        .replaceAll(RegExp(r'Controller$', caseSensitive: false), '')
        .toLowerCase();
  }

  static bool _isSecretFileName(String name) {
    final lower = name.toLowerCase();
    if (lower == '.env' ||
        lower.startsWith('.env.local') ||
        lower.startsWith('.env.prod')) {
      return true;
    }
    return lower.endsWith('.pem') ||
        lower.endsWith('.key') ||
        lower.endsWith('.p12') ||
        lower.contains('secret') ||
        lower.contains('credential');
  }

  static bool _looksLikeEntrypoint(String lowerName) {
    return lowerName.startsWith('main.') ||
        lowerName.startsWith('app.') ||
        lowerName.startsWith('server.') ||
        lowerName.startsWith('index.') ||
        lowerName == 'program.cs' ||
        lowerName == 'routes.rb' ||
        lowerName == 'manage.py' ||
        lowerName == 'artisan';
  }

  static bool _looksLikeConfig(String lowerName) {
    return lowerName == 'dockerfile' ||
        lowerName.startsWith('docker-compose') ||
        lowerName.startsWith('compose.') ||
        lowerName == 'makefile' ||
        lowerName == 'justfile' ||
        lowerName.startsWith('taskfile.') ||
        lowerName.endsWith('.toml') ||
        lowerName.endsWith('.yaml') ||
        lowerName.endsWith('.yml') ||
        lowerName == 'package.json' ||
        lowerName == 'composer.json' ||
        lowerName == 'gemfile';
  }

  String _safeRead(File file) {
    try {
      return file.readAsStringSync();
    } catch (_) {
      return '';
    }
  }
}
