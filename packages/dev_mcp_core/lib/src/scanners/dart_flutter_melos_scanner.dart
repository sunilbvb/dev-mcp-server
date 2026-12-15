import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'capability_scanner.dart';
import 'scanner_utils.dart';

/// Scans Melos workspaces, Flutter/Dart packages, build_runner/l10n configs, and Shelf routes.
class DartFlutterMelosScanner implements CapabilityScanner {
  static final RegExp _shelfRoutePattern = RegExp(
    r'''\b[A-Za-z_][A-Za-z0-9_]*\.(get|post|put|patch|delete)\s*\(\s*['"]([^'"]+)['"]''',
  );

  static final RegExp _goRoutePattern = RegExp(
    r'''(?:GoRoute|AutoRoute)\s*\([^)]*?\bpath\s*:\s*['"]([^'"]+)['"]''',
  );

  @override
  String get id => 'dart_flutter_melos';

  @override
  bool supports(ProjectProfile profile) =>
      profile.detectedStacks.contains('Dart') ||
      profile.detectedStacks.contains('Flutter') ||
      profile.detectedStacks.contains('Melos Monorepo');

  @override
  List<CapabilityOperation> scan(Directory rootDir, ProjectProfile profile) {
    final ops = <CapabilityOperation>[];
    ops.addAll(_scanMelosYaml(rootDir, profile));

    final dartPackages = profile.packages
        .where((pkg) => pkg.stack == 'Dart' || pkg.stack == 'Flutter')
        .toList();

    for (final pkg in dartPackages) {
      ops.addAll(_scanPackage(rootDir, pkg, multiPackage: dartPackages.length > 1));
    }

    return ops;
  }

  List<CapabilityOperation> _scanMelosYaml(
    Directory rootDir,
    ProjectProfile profile,
  ) {
    final melosFile = File(p.join(rootDir.path, 'melos.yaml'));
    if (!melosFile.existsSync()) return const [];

    final ops = <CapabilityOperation>[
      CapabilityOperation(
        id: 'melos_list_packages',
        toolName: 'melos_list_packages',
        method: 'INSPECT',
        path: 'inspect://melos/packages',
        summary: 'List Melos workspace packages & dependencies',
        description:
            'Inspects all detected packages, paths, stacks, and dependencies in this Melos workspace.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [],
        sourceFile: 'melos.yaml',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'INSPECT',
          path: 'inspect://melos/packages',
          parameters: const [],
        ),
        metadata: {
          'inspectPayload': {
            'packages': profile.packages.map((pkg) => pkg.toJson()).toList(),
            'architectureHints': profile.architectureHints,
          },
        },
      ),
    ];

    try {
      final parsed = loadYaml(melosFile.readAsStringSync());
      if (parsed is! YamlMap || parsed['scripts'] is! YamlMap) {
        return ops;
      }

      final scripts = parsed['scripts'] as YamlMap;

      for (final entry in scripts.entries) {
        final name = entry.key.toString();
        final rawVal = entry.value;
        var description = 'Run Melos workspace script "$name"';
        var rawRun = '';
        if (rawVal is YamlMap) {
          if (rawVal['description'] != null) {
            description = rawVal['description'].toString().trim();
          }
          if (rawVal['run'] != null) {
            rawRun = rawVal['run'].toString().trim();
          }
        } else if (rawVal != null) {
          rawRun = rawVal.toString().trim();
        }

        final cleanName = toSnakeCase(name);
        final path = 'cli://melos/$name';
        const params = [
          ParameterSpec(
            name: 'extra_args',
            location: ParameterLocation.query,
            type: 'string',
            required: false,
            description: 'Optional extra arguments passed after --',
          ),
        ];

        ops.add(
          CapabilityOperation(
            id: 'melos_script_$cleanName',
            toolName: 'melos_$cleanName',
            method: 'CLI',
            path: path,
            summary: rawRun.isNotEmpty
                ? 'Melos "$name" ($rawRun)'
                : 'Melos script "$name"',
            description: description,
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.workspace,
            parameters: params,
            sourceFile: 'melos.yaml',
            sourceLine: 1,
            fingerprint: computeOperationFingerprint(
              method: 'CLI',
              path: path,
              parameters: params,
            ),
            metadata: {
              'executable': 'melos',
              'baseArgs': ['run', name, '--no-select'],
              'workingDirectory': '.',
              'stack': 'Melos',
            },
          ),
        );
      }

      return ops;
    } catch (_) {
      return const [];
    }
  }

  List<CapabilityOperation> _scanPackage(
    Directory rootDir,
    WorkspacePackage pkg, {
    required bool multiPackage,
  }) {
    final ops = <CapabilityOperation>[];
    final isFlutter = pkg.stack == 'Flutter';
    final exe = isFlutter ? 'flutter' : 'dart';
    final pkgSuffix = multiPackage ? '_${toSnakeCase(pkg.name)}' : '';
    final pkgScopeLabel = multiPackage ? ' (${pkg.name})' : '';
    final pkgDir = pkg.relativePath == '.'
        ? rootDir
        : Directory(p.join(rootDir.path, pkg.relativePath));
    final pubspecRel = pkg.relativePath == '.'
        ? 'pubspec.yaml'
        : p.join(pkg.relativePath, 'pubspec.yaml');

    // 1. Analyze (read-only)
    final analyzePath = 'cli://$exe/${pkg.name}/analyze';
    ops.add(
      CapabilityOperation(
        id: '${exe}_analyze$pkgSuffix',
        toolName: '${exe}_analyze$pkgSuffix',
        method: 'CLI',
        path: analyzePath,
        summary: 'Run $exe analyze$pkgScopeLabel',
        description: 'Static analysis check via `$exe analyze`$pkgScopeLabel.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [],
        sourceFile: pubspecRel,
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'CLI',
          path: analyzePath,
          parameters: const [],
        ),
        metadata: {
          'executable': exe,
          'baseArgs': ['analyze'],
          'workingDirectory': pkg.relativePath,
          'packageName': pkg.name,
        },
      ),
    );

    // 2. Test (read-only)
    if (Directory(p.join(pkgDir.path, 'test')).existsSync()) {
      final testPath = 'cli://$exe/${pkg.name}/test';
      const testParams = [
        ParameterSpec(
          name: 'extra_args',
          location: ParameterLocation.query,
          type: 'string',
          required: false,
          description: 'Optional test file or filter flags',
        ),
      ];
      ops.add(
        CapabilityOperation(
          id: '${exe}_test$pkgSuffix',
          toolName: '${exe}_test$pkgSuffix',
          method: 'CLI',
          path: testPath,
          summary: 'Run $exe test$pkgScopeLabel',
          description: 'Executes test suite via `$exe test`$pkgScopeLabel.',
          safety: OperationSafety.readOnly,
          enabled: true,
          requiresConfirmation: false,
          source: OperationSource.workspace,
          parameters: testParams,
          sourceFile: pubspecRel,
          sourceLine: 1,
          fingerprint: computeOperationFingerprint(
            method: 'CLI',
            path: testPath,
            parameters: testParams,
          ),
          metadata: {
            'executable': exe,
            'baseArgs': ['test'],
            'workingDirectory': pkg.relativePath,
            'packageName': pkg.name,
          },
        ),
      );
    }

    // 3. build_runner (write)
    if (pkg.dependencies.contains('build_runner')) {
      final brPath = 'cli://dart/${pkg.name}/build_runner';
      ops.add(
        CapabilityOperation(
          id: 'dart_build_runner$pkgSuffix',
          toolName: 'dart_build_runner$pkgSuffix',
          method: 'CLI',
          path: brPath,
          summary: 'Run build_runner codegen$pkgScopeLabel',
          description:
              'Runs `dart run build_runner build --delete-conflicting-outputs`$pkgScopeLabel.',
          safety: OperationSafety.write,
          enabled: false,
          requiresConfirmation: false,
          source: OperationSource.workspace,
          parameters: const [],
          sourceFile: pubspecRel,
          sourceLine: 1,
          fingerprint: computeOperationFingerprint(
            method: 'CLI',
            path: brPath,
            parameters: const [],
          ),
          metadata: {
            'executable': 'dart',
            'baseArgs': [
              'run',
              'build_runner',
              'build',
              '--delete-conflicting-outputs',
            ],
            'workingDirectory': pkg.relativePath,
            'packageName': pkg.name,
          },
        ),
      );
    }

    // 4. Flutter l10n codegen (write)
    if (isFlutter && File(p.join(pkgDir.path, 'l10n.yaml')).existsSync()) {
      final l10nPath = 'cli://flutter/${pkg.name}/gen_l10n';
      ops.add(
        CapabilityOperation(
          id: 'flutter_gen_l10n$pkgSuffix',
          toolName: 'flutter_gen_l10n$pkgSuffix',
          method: 'CLI',
          path: l10nPath,
          summary: 'Generate Flutter l10n localizations$pkgScopeLabel',
          description: 'Runs `flutter gen-l10n`$pkgScopeLabel.',
          safety: OperationSafety.write,
          enabled: false,
          requiresConfirmation: false,
          source: OperationSource.workspace,
          parameters: const [],
          sourceFile: pkg.relativePath == '.'
              ? 'l10n.yaml'
              : p.join(pkg.relativePath, 'l10n.yaml'),
          sourceLine: 1,
          fingerprint: computeOperationFingerprint(
            method: 'CLI',
            path: l10nPath,
            parameters: const [],
          ),
          metadata: {
            'executable': 'flutter',
            'baseArgs': ['gen-l10n'],
            'workingDirectory': pkg.relativePath,
            'packageName': pkg.name,
          },
        ),
      );
    }

    // 5. Shelf / shelf_router HTTP routes inside Dart packages
    if (pkg.dependencies.contains('shelf_router') ||
        pkg.dependencies.contains('shelf')) {
      final dartFiles = collectSourceFiles(pkgDir, extensions: {'.dart'});
      for (final file in dartFiles) {
        String content;
        try {
          content = file.readAsStringSync();
        } catch (_) {
          continue;
        }
        if (!content.contains('shelf_router') && !content.contains('Router')) {
          continue;
        }
        final relFile = p.relative(file.path, from: rootDir.path);
        for (final m in _shelfRoutePattern.allMatches(content)) {
          final method = m.group(1)!.toUpperCase();
          final rawRoute = m.group(2)!.replaceAllMapped(
            RegExp(r'<([A-Za-z_][A-Za-z0-9_]*)>'),
            (match) => ':${match.group(1)}',
          );
          final fullPath = normalizeRoutePath(rawRoute);
          final params = extractPathParams(fullPath);
          final toolName = buildToolName(method, fullPath);
          final id = 'shelf_${method.toLowerCase()}_${toSnakeCase(fullPath)}';
          ops.add(
            CapabilityOperation(
              id: id,
              toolName: toolName,
              method: method,
              path: fullPath,
              summary: '$method $fullPath (Shelf)',
              description: 'Dart Shelf route $method $fullPath',
              safety: OperationSafety.write,
              enabled: false,
              requiresConfirmation: false,
              source: OperationSource.workspace,
              parameters: params,
              sourceFile: relFile,
              sourceLine: lineNumberForOffset(content, m.start),
              fingerprint: computeOperationFingerprint(
                method: method,
                path: fullPath,
                parameters: params,
              ),
              metadata: {'packageName': pkg.name},
            ),
          );
        }
      }
    }

    // 6. Flutter GoRouter / AutoRoute navigation routes (read-only INSPECT tool)
    if (isFlutter &&
        (pkg.dependencies.contains('go_router') ||
            pkg.dependencies.contains('auto_route'))) {
      final discoveredRoutes = <Map<String, dynamic>>[];
      final dartFiles = collectSourceFiles(pkgDir, extensions: {'.dart'});
      for (final file in dartFiles) {
        String content;
        try {
          content = file.readAsStringSync();
        } catch (_) {
          continue;
        }
        final relFile = p.relative(file.path, from: rootDir.path);
        for (final m in _goRoutePattern.allMatches(content)) {
          discoveredRoutes.add({
            'path': m.group(1)!,
            'sourceFile': relFile,
            'sourceLine': lineNumberForOffset(content, m.start),
          });
        }
      }

      if (discoveredRoutes.isNotEmpty) {
        final routeInspectPath = 'inspect://flutter/${pkg.name}/routes';
        ops.add(
          CapabilityOperation(
            id: 'flutter_list_routes$pkgSuffix',
            toolName: 'flutter_list_routes$pkgSuffix',
            method: 'INSPECT',
            path: routeInspectPath,
            summary: 'List Flutter navigation routes$pkgScopeLabel',
            description:
                'Returns all discovered GoRouter/AutoRoute paths and source locations$pkgScopeLabel.',
            safety: OperationSafety.readOnly,
            enabled: true,
            requiresConfirmation: false,
            source: OperationSource.workspace,
            parameters: const [],
            sourceFile: discoveredRoutes.first['sourceFile'] as String,
            sourceLine: discoveredRoutes.first['sourceLine'] as int,
            fingerprint: computeOperationFingerprint(
              method: 'INSPECT',
              path: routeInspectPath,
              parameters: const [],
            ),
            metadata: {
              'packageName': pkg.name,
              'inspectPayload': {
                'package': pkg.name,
                'routes': discoveredRoutes,
              },
            },
          ),
        );
      }
    }

    return ops;
  }
}
