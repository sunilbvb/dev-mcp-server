import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../grouping/workflow_grouper.dart';
import '../models/capability_report.dart';
import '../safety/safety_classifier.dart';
import 'capability_scanner.dart';
import 'cli_scanner.dart';
import 'dart_flutter_melos_scanner.dart';
import 'db_schema_scanner.dart';
import 'dev_loop_profile.dart';
import 'env_scanner.dart';
import 'express_scanner.dart';
import 'fastapi_scanner.dart';
import 'multi_stack_route_scanner.dart';
import 'openapi_scanner.dart';
import 'rules_scanner.dart';
import 'scanner_utils.dart';
import 'stack_detector.dart';
import 'universal_fallback_scanner.dart';

/// Orchestrates stack detection, capability extraction, safety classification, and grouping.
class ProjectScanner {
  ProjectScanner({
    StackDetector? stackDetector,
    OpenApiScanner? openApiScanner,
    ExpressScanner? expressScanner,
    FastApiScanner? fastApiScanner,
    CliScanner? cliScanner,
    DbSchemaScanner? dbSchemaScanner,
    EnvScanner? envScanner,
    SafetyClassifier? safetyClassifier,
    WorkflowGrouper? workflowGrouper,
    UniversalFallbackScanner? fallbackScanner,
    List<CapabilityScanner>? scanners,
  })  : _stackDetector = stackDetector ?? StackDetector(),
        _openApiScanner = openApiScanner ?? OpenApiScanner(),
        _expressScanner = expressScanner ?? ExpressScanner(),
        _fastApiScanner = fastApiScanner ?? FastApiScanner(),
        _cliScanner = cliScanner ?? CliScanner(),
        _dbSchemaScanner = dbSchemaScanner ?? DbSchemaScanner(),
        _envScanner = envScanner ?? EnvScanner(),
        _safetyClassifier = safetyClassifier ?? SafetyClassifier(),
        _workflowGrouper = workflowGrouper ?? WorkflowGrouper(),
        _fallbackScanner = fallbackScanner ?? UniversalFallbackScanner(),
        _scanners = scanners ??
            [
              DartFlutterMelosScanner(),
              MultiStackRouteScanner(),
              RulesScanner(),
              UniversalFallbackScanner(),
            ];

  final StackDetector _stackDetector;
  final OpenApiScanner _openApiScanner;
  final ExpressScanner _expressScanner;
  final FastApiScanner _fastApiScanner;
  final CliScanner _cliScanner;
  final DbSchemaScanner _dbSchemaScanner;
  final EnvScanner _envScanner;
  final SafetyClassifier _safetyClassifier;
  final WorkflowGrouper _workflowGrouper;
  final UniversalFallbackScanner _fallbackScanner;
  final List<CapabilityScanner> _scanners;

  CapabilityReport scan(
    String projectPath, {
    CapabilityReport? existingReport,
  }) {
    final rootDir = Directory(p.normalize(p.absolute(projectPath)));
    if (!rootDir.existsSync()) {
      throw ArgumentError('Project directory does not exist: $projectPath');
    }

    final profile = _stackDetector.detect(rootDir);
    final openApiResult = _openApiScanner.scan(rootDir);
    final expressOps = _expressScanner.scan(rootDir);
    final fastApiOps = _fastApiScanner.scan(rootDir);
    final cliOps = _cliScanner.scan(rootDir);
    final dbOps = _dbSchemaScanner.scan(rootDir);
    final envRequirements = _envScanner.scan(rootDir);

    final pluginOps = <CapabilityOperation>[];
    for (final scanner in _scanners) {
      if (scanner.supports(profile)) {
        pluginOps.addAll(scanner.scan(rootDir, profile));
      }
    }

    final stacks = <String>{
      ...profile.detectedStacks,
      if (openApiResult.operations.isNotEmpty) 'OpenAPI',
      if (expressOps.isNotEmpty) 'Node/Express',
      if (fastApiOps.isNotEmpty) 'Python/FastAPI',
      if (cliOps.isNotEmpty) 'CLI Scripts',
      if (dbOps.isNotEmpty) 'DB Schema',
    }.toList();

    // Prefer source scanners when overlapping, or merge cleanly by METHOD + PATH.
    final merged = <String, CapabilityOperation>{};
    for (final op in [
      ...openApiResult.operations,
      ...expressOps,
      ...fastApiOps,
      ...cliOps,
      ...dbOps,
      ...pluginOps,
    ]) {
      final key = op.source == OperationSource.cli ||
              op.source == OperationSource.dbSchema ||
              op.source == OperationSource.workspace ||
              (op.source == OperationSource.rules &&
                  op.method.toUpperCase() == 'CLI')
          ? op.id
          : '${op.method.toUpperCase()} ${normalizeRoutePath(op.path)}';
      merged.putIfAbsent(key, () => op);
    }

    // If no route, CLI, DB, or custom capabilities were found on a non-empty
    // codebase (unstandardized/undocumented/proprietary stack), automatically
    // synthesize baseline read-only inspection capabilities.
    if (merged.isEmpty) {
      final baseline = _fallbackScanner.synthesizeBaselineOperations(rootDir, profile);
      for (final op in baseline) {
        merged.putIfAbsent(op.id, () => op);
      }
      if (baseline.isNotEmpty && !stacks.contains('Generic Codebase')) {
        stacks.add('Generic Codebase');
      }
    }

    final classified = merged.values.map(_safetyClassifier.classify).toList()
      ..sort((a, b) => '${a.path} ${a.method}'.compareTo('${b.path} ${b.method}'));

    final groups = _workflowGrouper.group(classified);
    final opToGroup = <String, String>{};
    for (final g in groups) {
      for (final opId in g.operationIds) {
        opToGroup[opId] = g.id;
      }
    }

    var finalOps = classified
        .map((op) => op.copyWith(groupId: opToGroup[op.id]))
        .toList();

    // Preserve user toggles and descriptions when regenerating/re-scanning.
    if (existingReport != null) {
      final previousById = {for (final op in existingReport.operations) op.id: op};
      finalOps = finalOps.map((op) {
        final prev = previousById[op.id];
        if (prev == null) return op;
        return op.copyWith(
          enabled: prev.enabled,
          toolName: prev.toolName,
          description: prev.description,
          requiresConfirmation: prev.requiresConfirmation,
        );
      }).toList();
    }

    final projectName = _detectProjectName(rootDir);
    final baseUrl = existingReport?.baseUrl ??
        openApiResult.detectedBaseUrl ??
        _expressScanner.detectBaseUrl(rootDir) ??
        ((fastApiOps.isNotEmpty ||
                stacks.contains('Django') ||
                stacks.contains('PHP/Laravel'))
            ? 'http://localhost:8000'
            : (stacks.contains('Phoenix')
                ? 'http://localhost:4000'
                : (stacks.contains('ASP.NET')
                    ? 'http://localhost:5000'
                    : ((stacks.contains('Go') ||
                            stacks.contains('Rust') ||
                            stacks.contains('JVM') ||
                            stacks.contains('Dart/Shelf'))
                        ? 'http://localhost:8080'
                        : 'http://localhost:3000'))));

    final report = CapabilityReport(
      schemaVersion: '1.0',
      projectName: projectName,
      projectPath: rootDir.path,
      detectedStacks: stacks,
      baseUrl: baseUrl,
      scannedAt: DateTime.now().toUtc(),
      operations: finalOps,
      groups: groups,
      envRequirements: envRequirements,
      useGroupedTools: existingReport?.useGroupedTools ?? false,
      useLazyTools: existingReport?.useLazyTools ?? false,
      includeDevLoop: existingReport?.includeDevLoop ?? false,
      authHeaderName: existingReport?.authHeaderName ?? '',
      authEnvVar: existingReport?.authEnvVar ?? _guessAuthEnvVar(envRequirements),
      profile: profile.copyWith(detectedStacks: stacks),
    );

    return report.includeDevLoop
        ? DevLoopProfileBuilder().apply(report, enable: true)
        : report;
  }

  String _detectProjectName(Directory rootDir) {
    final pkgFile = File(p.join(rootDir.path, 'package.json'));
    if (pkgFile.existsSync()) {
      try {
        final decoded = jsonDecode(pkgFile.readAsStringSync());
        if (decoded is Map && decoded['name'] is String) {
          final name = (decoded['name'] as String).trim();
          if (name.isNotEmpty) return name;
        }
      } catch (_) {}
    }
    for (final yamlName in ['melos.yaml', 'pubspec.yaml']) {
      final f = File(p.join(rootDir.path, yamlName));
      if (f.existsSync()) {
        try {
          final decoded = loadYaml(f.readAsStringSync());
          if (decoded is YamlMap && decoded['name'] != null) {
            final name = decoded['name'].toString().trim();
            if (name.isNotEmpty) return name;
          }
        } catch (_) {}
      }
    }
    return p.basename(rootDir.path);
  }

  String _guessAuthEnvVar(List<EnvRequirement> envs) {
    for (final env in envs) {
      if (env.isSecretLike &&
          (env.name.contains('TOKEN') || env.name.contains('KEY'))) {
        return env.name;
      }
    }
    return '';
  }
}
