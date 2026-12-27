import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/project_profile.dart';
import 'scanner_utils.dart';

/// Detects tech stacks, workspace packages, architecture patterns, required configs,
/// and recommended structure templates for a project directory.
class StackDetector {
  ProjectProfile detect(Directory rootDir) {
    final stacks = <String>{};
    final hints = <String>{};
    final packages = <WorkspacePackage>[];
    final configReqs = <ConfigRequirement>[];
    final readinessNotes = <String>[];

    final melosFile = File(p.join(rootDir.path, 'melos.yaml'));
    final rootPubspec = File(p.join(rootDir.path, 'pubspec.yaml'));
    final rootPkgJson = File(p.join(rootDir.path, 'package.json'));
    final pnpmWorkspace = File(p.join(rootDir.path, 'pnpm-workspace.yaml'));
    final turboFile = File(p.join(rootDir.path, 'turbo.json'));
    final nxFile = File(p.join(rootDir.path, 'nx.json'));
    final pyprojectFile = File(p.join(rootDir.path, 'pyproject.toml'));
    final reqTxtFile = File(p.join(rootDir.path, 'requirements.txt'));
    final goModFile = File(p.join(rootDir.path, 'go.mod'));
    final cargoFile = File(p.join(rootDir.path, 'Cargo.toml'));
    final pomFile = File(p.join(rootDir.path, 'pom.xml'));
    final gradleFile = File(p.join(rootDir.path, 'build.gradle'));
    final gradleKtsFile = File(p.join(rootDir.path, 'build.gradle.kts'));
    final rulesFile = File(p.join(rootDir.path, '.dev-mcp', 'rules.yaml'));
    final analysisOptions = File(p.join(rootDir.path, 'analysis_options.yaml'));

    if (rulesFile.existsSync()) {
      hints.add('custom-rules-yaml');
    }

    // 1. Dart / Flutter / Melos detection
    final pubspecFiles = _findManifestFiles(rootDir, 'pubspec.yaml');
    final hasMelos = melosFile.existsSync();
    if (hasMelos) {
      stacks.add('Melos Monorepo');
      stacks.add('Dart');
      hints.add('melos-monorepo');
    }

    String? sdkConstraint;
    var hasFlutter = false;
    var hasBuildRunner = false;
    var hasL10n = File(p.join(rootDir.path, 'l10n.yaml')).existsSync();

    for (final pubFile in pubspecFiles) {
      final parsed = _tryParseYaml(pubFile);
      if (parsed == null) continue;
      final relDir = _relativeDir(rootDir, pubFile.parent);
      final name = parsed['name']?.toString().trim();
      final deps = _extractYamlKeys(parsed['dependencies']);
      final devDeps = _extractYamlKeys(parsed['dev_dependencies']);
      final allDeps = {...deps, ...devDeps};

      final isFlutterPkg = _hasFlutterDependency(parsed) ||
          Directory(p.join(pubFile.parent.path, 'android')).existsSync() ||
          Directory(p.join(pubFile.parent.path, 'ios')).existsSync();
      if (isFlutterPkg) {
        hasFlutter = true;
        stacks.add('Flutter');
      }
      stacks.add('Dart');

      final envMap = parsed['environment'];
      if (envMap is Map && envMap['sdk'] != null && sdkConstraint == null) {
        sdkConstraint = envMap['sdk'].toString();
      }

      if (allDeps.contains('build_runner')) hasBuildRunner = true;
      if (allDeps.contains('flutter_bloc') || allDeps.contains('bloc')) {
        hints.add('bloc');
      }
      if (allDeps.contains('flutter_riverpod') ||
          allDeps.contains('riverpod')) {
        hints.add('riverpod');
      }
      if (allDeps.contains('provider')) hints.add('provider');
      if (allDeps.contains('go_router')) hints.add('go_router');
      if (allDeps.contains('auto_route')) hints.add('auto_route');
      if (allDeps.contains('shelf') || allDeps.contains('shelf_router')) {
        stacks.add('Dart/Shelf');
      }
      if (allDeps.contains('dart_frog')) {
        stacks.add('Dart Frog');
      }
      if (allDeps.contains('drift') ||
          allDeps.contains('floor') ||
          allDeps.contains('isar')) {
        hints.add('local-db');
      }
      if (File(p.join(pubFile.parent.path, 'l10n.yaml')).existsSync()) {
        hasL10n = true;
      }

      // Detect folder layout hints within this Dart/Flutter package
      _detectDartFolderHints(pubFile.parent, hints);

      packages.add(
        WorkspacePackage(
          name: (name != null && name.isNotEmpty)
              ? name
              : (relDir == '.' ? p.basename(rootDir.path) : p.basename(relDir)),
          relativePath: relDir,
          stack: isFlutterPkg ? 'Flutter' : 'Dart',
          dependencies: allDeps.toList()..sort(),
        ),
      );
    }

    if (pubspecFiles.length > 1 && !hasMelos) {
      hints.add('multi-package-dart');
      readinessNotes.add(
        'Multiple pubspec.yaml packages found (${pubspecFiles.length}), but no melos.yaml at the root.',
      );
    }

    // 2. Node.js / TypeScript detection
    final pkgJsonFiles = _findManifestFiles(rootDir, 'package.json');
    var hasNode = false;
    var hasNext = false;
    var hasNest = false;
    var hasExpress = false;

    for (final pkgFile in pkgJsonFiles) {
      final parsed = _tryParseJsonMap(pkgFile);
      if (parsed == null) continue;
      hasNode = true;
      stacks.add('Node.js');
      final relDir = _relativeDir(rootDir, pkgFile.parent);
      final name = parsed['name']?.toString().trim();
      final deps = _extractJsonKeys(parsed['dependencies']);
      final devDeps = _extractJsonKeys(parsed['devDependencies']);
      final allDeps = {...deps, ...devDeps};

      if (allDeps.contains('typescript')) stacks.add('TypeScript');
      if (allDeps.contains('express')) {
        hasExpress = true;
        stacks.add('Node/Express');
      }
      if (allDeps.contains('fastify')) stacks.add('Fastify');
      if (allDeps.contains('hono')) stacks.add('Hono');
      if (allDeps.contains('koa')) stacks.add('Koa');
      if (allDeps.contains('@nestjs/core')) {
        hasNest = true;
        stacks.add('NestJS');
        hints.add('nestjs-modular');
      }
      if (allDeps.contains('next')) {
        hasNext = true;
        stacks.add('Next.js');
        if (Directory(p.join(pkgFile.parent.path, 'app')).existsSync() ||
            Directory(p.join(pkgFile.parent.path, 'src', 'app')).existsSync()) {
          hints.add('nextjs-app-router');
        }
      }
      if (allDeps.contains('prisma') || allDeps.contains('@prisma/client')) {
        hints.add('prisma');
      }
      if (parsed['workspaces'] != null) {
        hints.add('npm-workspaces');
      }

      packages.add(
        WorkspacePackage(
          name: (name != null && name.isNotEmpty)
              ? name
              : (relDir == '.' ? p.basename(rootDir.path) : p.basename(relDir)),
          relativePath: relDir,
          stack: hasNest
              ? 'NestJS'
              : (hasNext
                  ? 'Next.js'
                  : (hasExpress ? 'Node/Express' : 'Node.js')),
          dependencies: allDeps.toList()..sort(),
        ),
      );
    }

    if (pnpmWorkspace.existsSync()) hints.add('pnpm-workspaces');
    if (turboFile.existsSync()) hints.add('turborepo');
    if (nxFile.existsSync()) hints.add('nx-monorepo');

    // 3. Python detection
    final pyFiles = collectSourceFiles(rootDir, extensions: {'.py'});
    final hasPython =
        pyprojectFile.existsSync() || reqTxtFile.existsSync() || pyFiles.isNotEmpty;
    if (hasPython) {
      stacks.add('Python');
      final pyText = [
        if (pyprojectFile.existsSync()) _safeRead(pyprojectFile),
        if (reqTxtFile.existsSync()) _safeRead(reqTxtFile),
      ].join('\n').toLowerCase();
      if (pyText.contains('fastapi') ||
          pyFiles.any((f) => _safeRead(f).contains('FastAPI'))) {
        stacks.add('Python/FastAPI');
      }
      if (pyText.contains('django') ||
          File(p.join(rootDir.path, 'manage.py')).existsSync()) {
        stacks.add('Django');
      }
      if (pyText.contains('flask') ||
          pyFiles.any((f) => _safeRead(f).contains('Flask('))) {
        stacks.add('Flask');
      }
      if (pyText.contains('typer') || pyText.contains('click')) {
        hints.add('python-cli');
      }
    }

    // 4. Go / Rust / JVM detection
    if (goModFile.existsSync()) {
      stacks.add('Go');
      final mod = _safeRead(goModFile).toLowerCase();
      if (mod.contains('gin-gonic')) hints.add('go-gin');
      if (mod.contains('labstack/echo')) hints.add('go-echo');
      if (mod.contains('go-chi')) hints.add('go-chi');
    }
    if (cargoFile.existsSync()) {
      stacks.add('Rust');
      final cargo = _safeRead(cargoFile).toLowerCase();
      if (cargo.contains('axum')) hints.add('rust-axum');
      if (cargo.contains('actix-web')) hints.add('rust-actix');
    }
    if (pomFile.existsSync() ||
        gradleFile.existsSync() ||
        gradleKtsFile.existsSync()) {
      stacks.add('JVM');
    }

    // 4b. Polyglot / previously unsupported frameworks & contracts
    final rbFiles = collectSourceFiles(rootDir, extensions: {'.rb'});
    if (File(p.join(rootDir.path, 'Gemfile')).existsSync() || rbFiles.isNotEmpty) {
      stacks.add('Ruby');
      if (File(p.join(rootDir.path, 'config', 'routes.rb')).existsSync() ||
          rbFiles.any((f) => _safeRead(f).contains('Rails.application.routes'))) {
        stacks.add('Ruby/Rails');
      }
    }

    final phpFiles = collectSourceFiles(rootDir, extensions: {'.php'});
    final composerFile = File(p.join(rootDir.path, 'composer.json'));
    if (composerFile.existsSync() || phpFiles.isNotEmpty) {
      stacks.add('PHP');
      if (File(p.join(rootDir.path, 'artisan')).existsSync() ||
          (composerFile.existsSync() &&
              _safeRead(composerFile).toLowerCase().contains('laravel'))) {
        stacks.add('PHP/Laravel');
      }
    }

    final csFiles = collectSourceFiles(rootDir, extensions: {'.cs'});
    final csprojFiles = collectSourceFiles(rootDir, extensions: {'.csproj', '.sln'});
    if (csprojFiles.isNotEmpty || csFiles.isNotEmpty) {
      stacks.add('C#/.NET');
      if (csFiles.any((f) {
        final txt = _safeRead(f);
        return txt.contains('MapGet(') ||
            txt.contains('MapPost(') ||
            txt.contains('[HttpGet') ||
            txt.contains('[ApiController]');
      })) {
        stacks.add('ASP.NET');
      }
    }

    final exFiles = collectSourceFiles(rootDir, extensions: {'.ex', '.exs'});
    if (File(p.join(rootDir.path, 'mix.exs')).existsSync() || exFiles.isNotEmpty) {
      stacks.add('Elixir');
      if (exFiles.any((f) => _safeRead(f).contains('Phoenix.Router'))) {
        stacks.add('Phoenix');
      }
    }

    if (collectSourceFiles(rootDir, extensions: {'.graphql', '.gql'}).isNotEmpty) {
      stacks.add('GraphQL');
    }
    if (collectSourceFiles(rootDir, extensions: {'.proto'}).isNotEmpty) {
      stacks.add('gRPC/Protobuf');
    }
    if (File(p.join(rootDir.path, 'docker-compose.yml')).existsSync() ||
        File(p.join(rootDir.path, 'docker-compose.yaml')).existsSync() ||
        File(p.join(rootDir.path, 'compose.yml')).existsSync()) {
      hints.add('docker-compose');
    }
    if (File(p.join(rootDir.path, 'justfile')).existsSync() ||
        File(p.join(rootDir.path, 'Justfile')).existsSync() ||
        File(p.join(rootDir.path, 'Taskfile.yml')).existsSync() ||
        collectSourceFiles(rootDir, extensions: {'.sh'}).isNotEmpty) {
      hints.add('shell-or-task-scripts');
    }

    // Extension-based fallback when no standard manifest was found
    if (stacks.isEmpty) {
      final anyFallback = _detectFallbackLanguages(rootDir);
      if (anyFallback.isNotEmpty) {
        stacks.addAll(anyFallback);
        hints.add('unstandardized-layout');
      }
    }

    // 5. Spec / DB / Env / Config requirements
    final hasEnvExample = File(p.join(rootDir.path, '.env.example')).existsSync() ||
        File(p.join(rootDir.path, '.env.template')).existsSync();
    final hasEnv = File(p.join(rootDir.path, '.env')).existsSync();
    final hasOpenApi = collectSourceFiles(
      rootDir,
      extensions: {'.yaml', '.yml', '.json'},
    ).any((f) {
      final n = p.basename(f.path).toLowerCase();
      return n.contains('openapi') || n.contains('swagger');
    });
    final hasDbFiles =
        collectSourceFiles(rootDir, extensions: {'.sql', '.prisma'}).isNotEmpty;

    if (stacks.contains('Dart')) {
      configReqs.add(
        ConfigRequirement(
          id: 'toolchain_dart',
          name: sdkConstraint != null
              ? 'Dart SDK ($sdkConstraint)'
              : 'Dart SDK',
          category: 'toolchain',
          required: true,
          satisfied: _isExecutableOnPath('dart'),
          details: 'Required to run `dart analyze`, `dart test`, and generated MCP servers.',
          sourceFile: rootPubspec.existsSync() ? 'pubspec.yaml' : '',
        ),
      );
    }

    if (hasFlutter) {
      configReqs.add(
        ConfigRequirement(
          id: 'toolchain_flutter',
          name: 'Flutter SDK',
          category: 'toolchain',
          required: true,
          satisfied: _isExecutableOnPath('flutter'),
          details: 'Required for Flutter analyze, test, l10n, and app builds.',
          sourceFile: 'pubspec.yaml',
        ),
      );
    }

    if (hasMelos) {
      configReqs.add(
        ConfigRequirement(
          id: 'toolchain_melos',
          name: 'Melos CLI',
          category: 'toolchain',
          required: true,
          satisfied: _isExecutableOnPath('melos'),
          details: 'Required to execute `melos run <script>` and workspace commands.',
          sourceFile: 'melos.yaml',
        ),
      );
    }

    if (hasBuildRunner) {
      configReqs.add(
        const ConfigRequirement(
          id: 'config_build_runner',
          name: 'Dart build_runner codegen',
          category: 'architecture',
          required: false,
          satisfied: true,
          details: 'Code generation detected (freezed/json_serializable/drift).',
          sourceFile: 'pubspec.yaml',
        ),
      );
    }

    if (hasL10n) {
      configReqs.add(
        const ConfigRequirement(
          id: 'config_l10n',
          name: 'Flutter localization (l10n.yaml)',
          category: 'config',
          required: false,
          satisfied: true,
          details: 'Supports `flutter gen-l10n` capability.',
          sourceFile: 'l10n.yaml',
        ),
      );
    }

    if (stacks.contains('Dart') && !analysisOptions.existsSync() && !hasMelos) {
      configReqs.add(
        const ConfigRequirement(
          id: 'config_analysis_options',
          name: 'analysis_options.yaml',
          category: 'config',
          required: false,
          satisfied: false,
          details: 'Recommended for consistent `dart analyze` / `flutter analyze` lint rules.',
        ),
      );
    }

    if (hasNode) {
      configReqs.add(
        ConfigRequirement(
          id: 'toolchain_node',
          name: 'Node.js & npm',
          category: 'toolchain',
          required: true,
          satisfied: _isExecutableOnPath('node') && _isExecutableOnPath('npm'),
          details: 'Required to run npm scripts and Node backend services.',
          sourceFile: rootPkgJson.existsSync() ? 'package.json' : '',
        ),
      );
    }

    if (hasPython) {
      configReqs.add(
        ConfigRequirement(
          id: 'toolchain_python',
          name: 'Python 3',
          category: 'toolchain',
          required: true,
          satisfied:
              _isExecutableOnPath('python3') || _isExecutableOnPath('python'),
          details: 'Required for Python / FastAPI / CLI execution.',
          sourceFile: pyprojectFile.existsSync() ? 'pyproject.toml' : '',
        ),
      );
    }

    if (stacks.isNotEmpty) {
      configReqs.add(
        ConfigRequirement(
          id: 'env_example',
          name: '.env.example template',
          category: 'env',
          required: false,
          satisfied: hasEnvExample || hasEnv,
          details:
              'Declares required env key names safely without committing secret values.',
        ),
      );
    }

    if (rulesFile.existsSync()) {
      configReqs.add(
        const ConfigRequirement(
          id: 'custom_rules',
          name: '.dev-mcp/rules.yaml',
          category: 'architecture',
          required: false,
          satisfied: true,
          details: 'Custom architecture scanner rules configured.',
          sourceFile: '.dev-mcp/rules.yaml',
        ),
      );
    }

    if (stacks.isEmpty) {
      readinessNotes.add(
        'No known tech stack manifests (pubspec.yaml, melos.yaml, package.json, pyproject.toml, go.mod, Cargo.toml, OpenAPI) were found.',
      );
    } else if (hints.contains('unstandardized-layout')) {
      readinessNotes.add(
        'Non-standard or undocumented project layout detected (${stacks.join(', ')}). Universal fallback inspection and script scanning will be applied automatically; use --ai-discover or .dev-mcp/rules.yaml to map custom routes.',
      );
    }
    if (!hasOpenApi && !hasDbFiles && !rulesFile.existsSync() && !hasMelos) {
      if (hasFlutter &&
          !stacks.contains('Node/Express') &&
          !stacks.contains('Python/FastAPI')) {
        readinessNotes.add(
          'Flutter/Dart project detected. Adopt a Melos monorepo, Feature-First/Layer-First layout, or add .dev-mcp/rules.yaml to expose richer workspace & app tools.',
        );
      }
    }

    final suggestions = _buildSuggestions(
      stacks: stacks,
      hints: hints,
      hasMelos: hasMelos,
      hasFlutter: hasFlutter,
      hasDart: stacks.contains('Dart'),
      hasNode: hasNode,
      hasPython: hasPython,
      hasOpenApi: hasOpenApi,
      hasRules: rulesFile.existsSync(),
      packageCount: packages.length,
    );

    return ProjectProfile(
      detectedStacks: stacks.toList()..sort(),
      architectureHints: hints.toList()..sort(),
      packages: packages,
      configRequirements: configReqs,
      suggestions: suggestions,
      readinessNotes: readinessNotes,
    );
  }

  List<StructureSuggestion> _buildSuggestions({
    required Set<String> stacks,
    required Set<String> hints,
    required bool hasMelos,
    required bool hasFlutter,
    required bool hasDart,
    required bool hasNode,
    required bool hasPython,
    required bool hasOpenApi,
    required bool hasRules,
    required int packageCount,
  }) {
    final suggestions = <StructureSuggestion>[];

    if (hasDart || hasFlutter) {
      suggestions.add(
        StructureSuggestion(
          id: 'flutter-melos-monorepo',
          title: 'Melos Monorepo Architecture (Dart / Flutter)',
          stack: 'Flutter / Melos',
          description:
              'Organizes apps and shared packages under apps/ and packages/ with a root melos.yaml defining analyze, test, format, and build scripts.',
          unlocksSummary:
              'Unlocks melos run <script>, per-package dart/flutter analyze & test, and multi-package workspace tools.',
          recommended: !hasMelos && packageCount > 1,
          previewPaths: const [
            'melos.yaml',
            'analysis_options.yaml',
            'apps/',
            'packages/core/pubspec.yaml',
            'packages/core/lib/core.dart',
            '.env.example',
          ],
        ),
      );

      suggestions.add(
        StructureSuggestion(
          id: 'flutter-feature-first',
          title: 'Flutter Feature-First Clean Architecture',
          stack: 'Flutter',
          description:
              'Structures lib/ into core/ and features/<feature>/{data,domain,presentation}/ plus analysis_options.yaml and l10n.yaml.',
          unlocksSummary:
              'Unlocks feature discovery, flutter analyze/test, localization (gen-l10n), and feature-scoped rules.',
          recommended: hasFlutter &&
              !hasMelos &&
              !hints.contains('multi-package-dart') &&
              !hints.contains('feature-first'),
          previewPaths: const [
            'lib/core/config/app_config.dart',
            'lib/features/home/data/',
            'lib/features/home/domain/',
            'lib/features/home/presentation/',
            'l10n.yaml',
            'analysis_options.yaml',
            '.env.example',
            '.dev-mcp/rules.yaml',
          ],
        ),
      );

      suggestions.add(
        const StructureSuggestion(
          id: 'flutter-layer-first',
          title: 'Flutter Layer-First Architecture',
          stack: 'Flutter',
          description:
              'Structures lib/ by technical layers: models/, services/, repositories/, and screens/.',
          unlocksSummary:
              'Unlocks flutter analyze/test and layer-scoped capability rules in .dev-mcp/rules.yaml.',
          previewPaths: [
            'lib/models/',
            'lib/services/',
            'lib/repositories/',
            'lib/screens/',
            'analysis_options.yaml',
            '.env.example',
            '.dev-mcp/rules.yaml',
          ],
        ),
      );
    }

    if (hasNode || stacks.isEmpty) {
      suggestions.add(
        StructureSuggestion(
          id: 'node-express-modular',
          title: 'Modular Node / Express API Architecture',
          stack: 'Node/Express',
          description:
              'Creates modular Express route files under src/modules/ plus package.json scripts and .env.example.',
          unlocksSummary:
              'Unlocks automatic Express route, parameter, and npm script MCP tools.',
          recommended: hasNode &&
              !stacks.contains('Node/Express') &&
              !stacks.contains('Next.js') &&
              !stacks.contains('NestJS'),
          previewPaths: const [
            'src/modules/health/health.routes.js',
            'openapi.yaml',
            '.env.example',
          ],
        ),
      );
    }

    if (hasPython || stacks.isEmpty) {
      suggestions.add(
        StructureSuggestion(
          id: 'python-fastapi-modular',
          title: 'Modular FastAPI Router Architecture',
          stack: 'Python/FastAPI',
          description:
              'Creates app/routers/, app/schemas/, and app/main.py following FastAPI router & Pydantic schema conventions.',
          unlocksSummary:
              'Unlocks typed FastAPI route, Pydantic body, and OpenAPI MCP tools.',
          recommended: hasPython &&
              !stacks.contains('Python/FastAPI') &&
              !stacks.contains('Django') &&
              !stacks.contains('Flask'),
          previewPaths: const [
            'app/main.py',
            'app/routers/health.py',
            'app/schemas/health.py',
            '.env.example',
          ],
        ),
      );
    }

    if (!hasOpenApi) {
      suggestions.add(
        StructureSuggestion(
          id: 'openapi-starter',
          title: 'OpenAPI 3.0 Spec Contract (Any Backend Stack)',
          stack: 'OpenAPI',
          description:
              'Adds a clean openapi.yaml contract at the repo root so Go, Rust, Java, Dart, or legacy APIs expose typed MCP tools without changing source code.',
          unlocksSummary:
              'Unlocks typed HTTP endpoint MCP tools, input schemas, and workflow grouping.',
          isNonInvasive: true,
          recommended:
              stacks.contains('Go') ||
              stacks.contains('Rust') ||
              stacks.contains('JVM') ||
              stacks.isEmpty,
          previewPaths: const [
            'openapi.yaml',
            '.env.example',
          ],
        ),
      );
    }

    suggestions.add(
      StructureSuggestion(
        id: 'non-invasive-rules',
        title: 'Non-Invasive Custom Rules Adapter (.dev-mcp/rules.yaml)',
        stack: stacks.isEmpty ? 'Universal' : stacks.first,
        description:
            'Keeps your existing folder architecture untouched and maps your custom routes, scripts, or CLI commands declaratively via .dev-mcp/rules.yaml.',
        unlocksSummary:
            'Unlocks custom regex/glob extraction and explicit CLI/HTTP tools without refactoring existing files.',
        isNonInvasive: true,
        recommended: !hasRules && stacks.isNotEmpty && !hasFlutter && !hasNode && !hasPython,
        previewPaths: const [
          '.dev-mcp/rules.yaml',
          '.env.example',
        ],
      ),
    );

    return suggestions;
  }

  List<File> _findManifestFiles(Directory rootDir, String exactFileName) {
    final results = <File>[];
    const skipped = {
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
      '.symlinks',
      'Pods',
    };

    void visit(Directory dir, int depth) {
      if (depth > 5) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      for (final entity in entries) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (skipped.contains(name)) continue;
          visit(entity, depth + 1);
        } else if (entity is File && name == exactFileName) {
          results.add(entity);
        }
      }
    }

    visit(rootDir, 0);
    results.sort((a, b) => a.path.compareTo(b.path));
    return results;
  }

  void _detectDartFolderHints(Directory pkgDir, Set<String> hints) {
    final libDir = Directory(p.join(pkgDir.path, 'lib'));
    if (!libDir.existsSync()) return;
    final featuresDir = Directory(p.join(libDir.path, 'features'));
    if (featuresDir.existsSync()) {
      hints.add('feature-first');
      // Check if any feature uses clean-architecture folders
      try {
        for (final sub in featuresDir.listSync(followLinks: false)) {
          if (sub is Directory) {
            if (Directory(p.join(sub.path, 'data')).existsSync() &&
                Directory(p.join(sub.path, 'domain')).existsSync()) {
              hints.add('clean-architecture');
              break;
            }
          }
        }
      } catch (_) {}
    }

    final hasModels = Directory(p.join(libDir.path, 'models')).existsSync();
    final hasServices = Directory(p.join(libDir.path, 'services')).existsSync();
    final hasScreens = Directory(p.join(libDir.path, 'screens')).existsSync() ||
        Directory(p.join(libDir.path, 'pages')).existsSync();
    if (hasModels && (hasServices || hasScreens)) {
      hints.add('layer-first');
    }
  }

  Map<String, dynamic>? _tryParseYaml(File file) {
    try {
      final decoded = loadYaml(file.readAsStringSync());
      return _yamlToMap(decoded);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _yamlToMap(dynamic value) {
    if (value is YamlMap || value is Map) {
      final out = <String, dynamic>{};
      for (final entry in (value as Map).entries) {
        out[entry.key.toString()] = _yamlToPlain(entry.value);
      }
      return out;
    }
    return null;
  }

  dynamic _yamlToPlain(dynamic value) {
    if (value is YamlMap || value is Map) {
      return _yamlToMap(value);
    }
    if (value is YamlList || value is List) {
      return (value as List).map(_yamlToPlain).toList();
    }
    return value;
  }

  Map<String, dynamic>? _tryParseJsonMap(File file) {
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  Set<String> _extractYamlKeys(dynamic raw) {
    if (raw is Map) {
      return raw.keys.map((e) => e.toString()).toSet();
    }
    return const {};
  }

  Set<String> _extractJsonKeys(dynamic raw) {
    if (raw is Map) {
      return raw.keys.map((e) => e.toString()).toSet();
    }
    return const {};
  }

  bool _hasFlutterDependency(Map<String, dynamic> pubspec) {
    final deps = pubspec['dependencies'];
    if (deps is Map) {
      final flutterVal = deps['flutter'];
      if (flutterVal is Map && flutterVal['sdk'] == 'flutter') return true;
      if (deps.containsKey('flutter_test')) return true;
    }
    final devDeps = pubspec['dev_dependencies'];
    if (devDeps is Map && devDeps.containsKey('flutter_test')) return true;
    return pubspec.containsKey('flutter');
  }

  String _relativeDir(Directory rootDir, Directory targetDir) {
    final rel = p.relative(targetDir.path, from: rootDir.path);
    return rel.isEmpty ? '.' : rel;
  }

  List<String> _detectFallbackLanguages(Directory rootDir) {
    final found = <String>{};
    final cFiles = collectSourceFiles(rootDir, extensions: {'.c', '.h', '.cpp', '.hpp'});
    if (cFiles.isNotEmpty) found.add('C/C++');
    if (collectSourceFiles(rootDir, extensions: {'.lua'}).isNotEmpty) found.add('Lua');
    if (collectSourceFiles(rootDir, extensions: {'.zig'}).isNotEmpty) found.add('Zig');
    if (collectSourceFiles(rootDir, extensions: {'.swift'}).isNotEmpty) found.add('Swift');
    if (collectSourceFiles(rootDir, extensions: {'.sh', '.ps1'}).isNotEmpty) {
      found.add('Shell Scripts');
    }
    return found.toList()..sort();
  }

  String _safeRead(File f) {
    try {
      return f.readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  bool _isExecutableOnPath(String executable) {
    final pathEnv = Platform.environment['PATH'] ?? '';
    if (pathEnv.isEmpty) return false;
    final sep = Platform.isWindows ? ';' : ':';
    final exts = Platform.isWindows
        ? const ['.exe', '.bat', '.cmd', '']
        : const [''];

    for (final dir in pathEnv.split(sep)) {
      if (dir.trim().isEmpty) continue;
      for (final ext in exts) {
        final candidate = File(p.join(dir.trim(), '$executable$ext'));
        if (candidate.existsSync()) return true;
      }
    }
    return false;
  }
}
