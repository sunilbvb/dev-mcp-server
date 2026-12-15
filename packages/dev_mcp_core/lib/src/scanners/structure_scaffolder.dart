import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'project_scanner.dart';
import 'stack_detector.dart';

class _TemplateEntry {
  const _TemplateEntry({
    required this.relativePath,
    required this.description,
    this.content,
  });

  final String relativePath;
  final String description;
  final String? content;
}

/// Preview of files/directories that `StructureScaffolder` will create or skip.
class StructurePlan {
  const StructurePlan({
    required this.templateId,
    required this.projectPath,
    required this.files,
  });

  final String templateId;
  final String projectPath;
  final List<PlannedStructureFile> files;

  int get createCount => files.where((f) => f.willCreate).length;
  int get skipCount => files.where((f) => !f.willCreate).length;

  Map<String, dynamic> toJson() => {
        'templateId': templateId,
        'projectPath': projectPath,
        'createCount': createCount,
        'skipCount': skipCount,
        'files': files.map((f) => f.toJson()).toList(),
      };
}

/// Result of applying a structure template and immediately re-scanning the project.
class StructureApplyResult {
  const StructureApplyResult({
    required this.plan,
    required this.report,
  });

  final StructurePlan plan;
  final CapabilityReport report;
}

/// Safely previews and scaffolds MCP-ready project structures or non-invasive adapters.
class StructureScaffolder {
  StructureScaffolder({
    ProjectScanner? scanner,
    StackDetector? stackDetector,
  })  : _scanner = scanner ?? ProjectScanner(),
        _stackDetector = stackDetector ?? StackDetector();

  final ProjectScanner _scanner;
  final StackDetector _stackDetector;

  static const Set<String> supportedTemplateIds = {
    'flutter-melos-monorepo',
    'flutter-feature-first',
    'flutter-layer-first',
    'node-express-modular',
    'python-fastapi-modular',
    'openapi-starter',
    'non-invasive-rules',
  };

  StructurePlan preview(
    String projectPath,
    String templateId, {
    bool overwrite = false,
  }) {
    if (!supportedTemplateIds.contains(templateId)) {
      throw ArgumentError(
        'Unknown template "$templateId". Supported: ${supportedTemplateIds.join(', ')}',
      );
    }

    final rootDir = Directory(p.normalize(p.absolute(projectPath)));
    final projectName = _safeName(p.basename(rootDir.path));
    final profile = rootDir.existsSync()
        ? _stackDetector.detect(rootDir)
        : const ProjectProfile();
    final entries = _entriesForTemplate(templateId, projectName, profile);

    final planned = <PlannedStructureFile>[];
    for (final entry in entries) {
      final fullPath = p.join(rootDir.path, entry.relativePath);
      final exists = File(fullPath).existsSync();
      final action = (!exists || overwrite) ? 'create' : 'skip';
      planned.add(
        PlannedStructureFile(
          relativePath: entry.relativePath,
          action: action,
          description: entry.description,
        ),
      );
    }

    return StructurePlan(
      templateId: templateId,
      projectPath: rootDir.path,
      files: planned,
    );
  }

  StructureApplyResult apply(
    String projectPath,
    String templateId, {
    bool overwrite = false,
  }) {
    final rootDir = Directory(p.normalize(p.absolute(projectPath)));
    if (!rootDir.existsSync()) {
      rootDir.createSync(recursive: true);
    }

    final projectName = _safeName(p.basename(rootDir.path));
    final profile = _stackDetector.detect(rootDir);
    final entries = _entriesForTemplate(templateId, projectName, profile);
    final plan = preview(rootDir.path, templateId, overwrite: overwrite);

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (!plan.files[i].willCreate) continue;

      final targetPath = p.join(rootDir.path, entry.relativePath);
      final file = File(targetPath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.content ?? '');
    }

    final report = _scanner.scan(rootDir.path);
    return StructureApplyResult(plan: plan, report: report);
  }

  List<_TemplateEntry> _entriesForTemplate(
    String templateId,
    String projectName,
    ProjectProfile profile,
  ) {
    switch (templateId) {
      case 'flutter-melos-monorepo':
        return [
          _TemplateEntry(
            relativePath: 'melos.yaml',
            description: 'Melos workspace config with analyze, test, format, and bootstrap scripts',
            content: '''name: $projectName

packages:
  - apps/**
  - packages/**

scripts:
  analyze:
    run: melos exec -- dart analyze .
    description: Run static analysis across all workspace packages.
  test:
    run: melos exec --dir-exists="test" -- dart test
    description: Run tests across all workspace packages.
  format:
    run: dart format --output=none --set-exit-if-changed .
    description: Verify Dart formatting across the workspace.
''',
          ),
          const _TemplateEntry(
            relativePath: 'analysis_options.yaml',
            description: 'Workspace lint configuration',
            content: '''include: package:lints/recommended.yaml
''',
          ),
          const _TemplateEntry(
            relativePath: 'apps/.gitkeep',
            description: 'Directory for runnable Flutter/Dart apps',
            content: '',
          ),
          _TemplateEntry(
            relativePath: 'packages/${projectName}_core/pubspec.yaml',
            description: 'Starter shared core package manifest',
            content: '''name: ${projectName}_core
description: Shared core package for $projectName.
version: 0.1.0
publish_to: none

environment:
  sdk: ^3.5.0
''',
          ),
          _TemplateEntry(
            relativePath: 'packages/${projectName}_core/lib/${projectName}_core.dart',
            description: 'Starter core library entrypoint',
            content: '''library ${projectName}_core;

String packageGreeting() => 'Hello from ${projectName}_core';
''',
          ),
          _TemplateEntry(
            relativePath: 'packages/${projectName}_core/test/${projectName}_core_test.dart',
            description: 'Starter core package unit test',
            content: '''import 'dart:io';

void main() {
  // Replace with package:test assertions when adding dev_dependencies.
  stdout.writeln('Core smoke check OK');
}
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template (never commit secrets)',
            content: '''# Declare environment variable names here (values stay local)
APP_ENV=development
''',
          ),
        ];

      case 'flutter-feature-first':
        return [
          const _TemplateEntry(
            relativePath: 'lib/core/config/app_config.dart',
            description: 'Shared application configuration',
            content: '''/// Core runtime configuration keys (populated via --dart-define or env).
class AppConfig {
  static const String env = String.fromEnvironment('APP_ENV', defaultValue: 'dev');
}
''',
          ),
          const _TemplateEntry(
            relativePath: 'lib/features/home/data/.gitkeep',
            description: 'Feature data layer (repositories & data sources)',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'lib/features/home/domain/.gitkeep',
            description: 'Feature domain layer (entities & use cases)',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'lib/features/home/presentation/.gitkeep',
            description: 'Feature presentation layer (widgets & state)',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'l10n.yaml',
            description: 'Flutter localization configuration (enables gen-l10n MCP tool)',
            content: '''arb-dir: lib/l10n
template-arb-file: app_en.arb
output-localization-file: app_localizations.dart
''',
          ),
          const _TemplateEntry(
            relativePath: 'analysis_options.yaml',
            description: 'Flutter/Dart analyzer configuration',
            content: '''linter:
  rules:
    prefer_const_constructors: true
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''APP_ENV=development
API_BASE_URL=http://localhost:3000
''',
          ),
          _TemplateEntry(
            relativePath: '.dev-mcp/rules.yaml',
            description: 'Declarative MCP rules tuned for Feature-First Flutter',
            content: '''# Custom MCP rules for Feature-First Flutter architecture
operations:
  - kind: cli
    toolName: flutter_pub_get
    summary: Fetch Flutter dependencies
    description: Runs flutter pub get in the project root
    safety: write
    executable: flutter
    args: [pub, get]
''',
          ),
        ];

      case 'flutter-layer-first':
        return [
          const _TemplateEntry(
            relativePath: 'lib/models/.gitkeep',
            description: 'Data models layer',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'lib/services/.gitkeep',
            description: 'API & platform services layer',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'lib/repositories/.gitkeep',
            description: 'Data repositories layer',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'lib/screens/.gitkeep',
            description: 'UI screens layer',
            content: '',
          ),
          const _TemplateEntry(
            relativePath: 'analysis_options.yaml',
            description: 'Flutter/Dart analyzer configuration',
            content: '''linter:
  rules:
    prefer_const_constructors: true
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''APP_ENV=development
API_BASE_URL=http://localhost:3000
''',
          ),
          const _TemplateEntry(
            relativePath: '.dev-mcp/rules.yaml',
            description: 'Declarative MCP rules for Layer-First Flutter',
            content: '''operations:
  - kind: cli
    toolName: flutter_pub_get
    summary: Fetch Flutter dependencies
    description: Runs flutter pub get in the project root
    safety: write
    executable: flutter
    args: [pub, get]
''',
          ),
        ];

      case 'node-express-modular':
        return [
          _TemplateEntry(
            relativePath: 'package.json',
            description: 'Node.js package manifest with Express scripts',
            content: const JsonEncoder.withIndent('  ').convert({
              'name': projectName,
              'version': '0.1.0',
              'private': true,
              'scripts': {
                'start': 'node src/index.js',
                'test': 'node --test',
              },
              'dependencies': {
                'express': '^4.21.0',
              },
            }),
          ),
          const _TemplateEntry(
            relativePath: 'src/modules/health/health.routes.js',
            description: 'Modular Express router for health checks',
            content: '''const express = require('express');
const router = express.Router();

// Health status endpoint
router.get('/health', (req, res) => {
  res.json({ status: 'ok' });
});

module.exports = router;
''',
          ),
          const _TemplateEntry(
            relativePath: 'src/index.js',
            description: 'Express app mounting modular routers',
            content: '''const express = require('express');
const healthRouter = require('./modules/health/health.routes');

const app = express();
app.use(express.json());
app.use('/api', healthRouter);

const port = process.env.PORT || 3000;
app.listen(port, () => console.log('Listening on', port));
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''PORT=3000
API_KEY=
''',
          ),
        ];

      case 'python-fastapi-modular':
        return [
          const _TemplateEntry(
            relativePath: 'requirements.txt',
            description: 'Python FastAPI dependencies',
            content: '''fastapi>=0.115.0
uvicorn>=0.30.0
pydantic>=2.8.0
''',
          ),
          const _TemplateEntry(
            relativePath: 'app/schemas/health.py',
            description: 'Pydantic response/request schemas',
            content: '''from pydantic import BaseModel


class HealthStatus(BaseModel):
    status: str = "ok"
''',
          ),
          const _TemplateEntry(
            relativePath: 'app/routers/health.py',
            description: 'Modular FastAPI router',
            content: '''from fastapi import APIRouter

router = APIRouter(prefix="/api")


@router.get("/health")
async def get_health():
    """Return service health status."""
    return {"status": "ok"}
''',
          ),
          const _TemplateEntry(
            relativePath: 'app/main.py',
            description: 'FastAPI application entrypoint',
            content: '''from fastapi import FastAPI
from app.routers import health

app = FastAPI()
app.include_router(health.router)
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''PORT=8000
API_TOKEN=
''',
          ),
        ];

      case 'openapi-starter':
        return [
          _TemplateEntry(
            relativePath: 'openapi.yaml',
            description: 'OpenAPI 3.0 contract exposing typed HTTP endpoints to MCP',
            content: '''openapi: 3.0.3
info:
  title: $projectName API
  version: 0.1.0
servers:
  - url: http://localhost:3000
paths:
  /health:
    get:
      operationId: get_health
      summary: Check service health
      responses:
        '200':
          description: Service is healthy
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''BASE_URL=http://localhost:3000
API_TOKEN=
''',
          ),
        ];

      case 'non-invasive-rules':
      default:
        final stackHint = profile.detectedStacks.isEmpty
            ? 'Generic'
            : profile.detectedStacks.join(', ');
        return [
          _TemplateEntry(
            relativePath: '.dev-mcp/rules.yaml',
            description: 'Non-invasive MCP capability rules (no existing files moved)',
            content: '''# Non-invasive MCP capability definitions for $projectName ($stackHint)
# Add explicit CLI/HTTP tools or regex file rules without changing your folder layout.
operations:
  - kind: cli
    toolName: check_git_status
    summary: Inspect git working tree status
    description: Runs git status --short in the repository root
    safety: readOnly
    executable: git
    args: [status, --short]

# Example pattern rule to extract custom routes from any source folder:
# rules:
#   - kind: http
#     pathContains: controllers/
#     extensions: [.go, .ts, .dart]
#     pattern: 'Route\\("(?<method>GET|POST)",\\s*"(?<path>[^"]+)"\\)'
''',
          ),
          const _TemplateEntry(
            relativePath: '.env.example',
            description: 'Safe env key template',
            content: '''# List required environment variable names here (no secret values)
APP_ENV=development
''',
          ),
        ];
    }
  }

  String _safeName(String raw) {
    final clean = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    final trimmed = clean.replaceAll(RegExp(r'^_+|_+$'), '');
    return trimmed.isEmpty ? 'my_project' : trimmed;
  }
}
