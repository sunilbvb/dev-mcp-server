import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../grouping/workflow_grouper.dart';
import '../models/capability_report.dart';
import '../models/project_profile.dart';
import 'scanner_utils.dart';

/// Enriches a [CapabilityReport] with Coding-Agent Dev-Loop tools (`git_changed_packages`,
/// `test_affected`, `app_start`, `app_logs`, `app_stop`, `verify_live_contract`)
/// when `--profile coding-agent` / `includeDevLoop` is enabled.
class DevLoopProfileBuilder {
  CapabilityReport apply(CapabilityReport report, {required bool enable}) {
    final withoutDevLoop = report.operations
        .where((op) => !op.id.startsWith('devloop_'))
        .toList();

    if (!enable) {
      final groups = WorkflowGrouper().group(withoutDevLoop);
      return report.copyWith(
        includeDevLoop: false,
        operations: withoutDevLoop,
        groups: groups,
      );
    }

    final startSpec = detectStartCommand(Directory(report.projectPath), report.profile);
    final testSpec = detectTestCommand(Directory(report.projectPath), report.profile);
    final packagePaths = (report.profile?.packages ?? const <WorkspacePackage>[])
        .map((pkg) => {'name': pkg.name, 'path': pkg.relativePath, 'stack': pkg.stack})
        .toList();

    final devLoopOps = <CapabilityOperation>[
      CapabilityOperation(
        id: 'devloop_git_changed_packages',
        toolName: 'devloop_git_changed_packages',
        method: 'DEVLOOP',
        path: 'devloop://git/changed',
        summary: 'Inspect git modified files and affected workspace packages',
        description:
            'Runs git status --short and maps modified files to workspace packages.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://git/changed',
          parameters: const [],
        ),
        metadata: {
          'action': 'git_changed',
          'packages': packagePaths,
        },
      ),
      CapabilityOperation(
        id: 'devloop_test_affected',
        toolName: 'devloop_test_affected',
        method: 'DEVLOOP',
        path: 'devloop://test/affected',
        summary: 'Run tests only for git-changed workspace packages (or root test suite)',
        description:
            'Determines changed packages from git status and executes the matching test command.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [
          ParameterSpec(
            name: 'packagePath',
            location: ParameterLocation.query,
            type: 'string',
            required: false,
            description: 'Optional specific package path to test',
          ),
        ],
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://test/affected',
          parameters: const [],
        ),
        metadata: {
          'action': 'test_affected',
          'packages': packagePaths,
          'defaultTestExecutable': testSpec['executable'],
          'defaultTestArgs': testSpec['args'],
        },
      ),
      CapabilityOperation(
        id: 'devloop_app_start',
        toolName: 'devloop_app_start',
        method: 'DEVLOOP',
        path: 'devloop://app/start',
        summary: 'Start the project dev server in the background and stream logs',
        description:
            'Starts the detected dev server (${startSpec['display']}), records its PID, and captures stdout/stderr to .dev-mcp/app.log.',
        safety: OperationSafety.write,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [
          ParameterSpec(
            name: 'command',
            location: ParameterLocation.body,
            type: 'string',
            required: false,
            description: 'Optional override start command (e.g. "npm run dev")',
          ),
        ],
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://app/start',
          parameters: const [],
        ),
        metadata: {
          'action': 'app_start',
          'executable': startSpec['executable'],
          'baseArgs': startSpec['args'],
          'displayCommand': startSpec['display'],
        },
      ),
      CapabilityOperation(
        id: 'devloop_app_logs',
        toolName: 'devloop_app_logs',
        method: 'DEVLOOP',
        path: 'devloop://app/logs',
        summary: 'Tail recent logs from the managed dev server',
        description:
            'Reads the last N lines from .dev-mcp/app.log and reports whether the managed dev server PID is running.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [
          ParameterSpec(
            name: 'lines',
            location: ParameterLocation.query,
            type: 'integer',
            required: false,
            description: 'Number of trailing lines to return (default 80)',
          ),
        ],
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://app/logs',
          parameters: const [],
        ),
        metadata: {'action': 'app_logs'},
      ),
      CapabilityOperation(
        id: 'devloop_app_stop',
        toolName: 'devloop_app_stop',
        method: 'DEVLOOP',
        path: 'devloop://app/stop',
        summary: 'Stop the managed background dev server process',
        description: 'Terminates the supervised dev server started by devloop_app_start.',
        safety: OperationSafety.write,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://app/stop',
          parameters: const [],
        ),
        metadata: {'action': 'app_stop'},
      ),
      CapabilityOperation(
        id: 'devloop_verify_live_contract',
        toolName: 'devloop_verify_live_contract',
        method: 'DEVLOOP',
        path: 'devloop://contract/verify',
        summary: 'Call a live GET endpoint and verify JSON shape & HTTP status',
        description:
            'Performs a live GET request against BASE_URL + routePath and reports status, latency, and JSON key shape.',
        safety: OperationSafety.readOnly,
        enabled: true,
        requiresConfirmation: false,
        source: OperationSource.workspace,
        parameters: const [
          ParameterSpec(
            name: 'routePath',
            location: ParameterLocation.query,
            type: 'string',
            required: true,
            description: 'Route path to verify (e.g. /notes or /health)',
          ),
        ],
        sourceFile: '.',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'DEVLOOP',
          path: 'devloop://contract/verify',
          parameters: const [],
        ),
        metadata: {'action': 'verify_contract'},
      ),
    ];

    final merged = [...withoutDevLoop, ...devLoopOps];
    final groups = WorkflowGrouper().group(merged);
    final opToGroup = <String, String>{};
    for (final g in groups) {
      for (final opId in g.operationIds) {
        opToGroup[opId] = g.id;
      }
    }
    final assigned = merged
        .map((op) => op.copyWith(groupId: opToGroup[op.id]))
        .toList();

    return report.copyWith(
      includeDevLoop: true,
      operations: assigned,
      groups: groups,
    );
  }

  /// Detects a best-effort dev server start command for the project.
  static Map<String, dynamic> detectStartCommand(
    Directory rootDir,
    ProjectProfile? profile,
  ) {
    final pkgJson = File(p.join(rootDir.path, 'package.json'));
    if (pkgJson.existsSync()) {
      try {
        final decoded = jsonDecode(pkgJson.readAsStringSync());
        if (decoded is Map && decoded['scripts'] is Map) {
          final scripts = Map<String, dynamic>.from(decoded['scripts'] as Map);
          if (scripts.containsKey('dev')) {
            return {
              'executable': 'npm',
              'args': ['run', 'dev'],
              'display': 'npm run dev',
            };
          }
          if (scripts.containsKey('start')) {
            return {
              'executable': 'npm',
              'args': ['start'],
              'display': 'npm start',
            };
          }
        }
      } catch (_) {}
    }

    final stacks = profile?.detectedStacks ?? const <String>[];
    if (stacks.contains('Python/FastAPI')) {
      return {
        'executable': 'uvicorn',
        'args': ['main:app', '--reload'],
        'display': 'uvicorn main:app --reload',
      };
    }
    if (stacks.contains('Django')) {
      return {
        'executable': 'python3',
        'args': ['manage.py', 'runserver'],
        'display': 'python3 manage.py runserver',
      };
    }
    if (stacks.contains('Go')) {
      return {
        'executable': 'go',
        'args': ['run', '.'],
        'display': 'go run .',
      };
    }
    if (stacks.contains('Rust')) {
      return {
        'executable': 'cargo',
        'args': ['run'],
        'display': 'cargo run',
      };
    }
    if (stacks.contains('Dart')) {
      return {
        'executable': 'dart',
        'args': ['run'],
        'display': 'dart run',
      };
    }
    return {
      'executable': '',
      'args': const <String>[],
      'display': 'pass {"command": "..."}',
    };
  }

  /// Detects a best-effort test command for the project.
  static Map<String, dynamic> detectTestCommand(
    Directory rootDir,
    ProjectProfile? profile,
  ) {
    final stacks = profile?.detectedStacks ?? const <String>[];
    if (stacks.contains('Flutter')) {
      return {'executable': 'flutter', 'args': ['test']};
    }
    if (stacks.contains('Dart')) {
      return {'executable': 'dart', 'args': ['test']};
    }
    if (File(p.join(rootDir.path, 'package.json')).existsSync()) {
      return {'executable': 'npm', 'args': ['test']};
    }
    if (stacks.contains('Python') ||
        stacks.contains('Python/FastAPI') ||
        stacks.contains('Django')) {
      return {'executable': 'pytest', 'args': const <String>[]};
    }
    if (stacks.contains('Go')) {
      return {'executable': 'go', 'args': ['test', './...']};
    }
    if (stacks.contains('Rust')) {
      return {'executable': 'cargo', 'args': ['test']};
    }
    return {'executable': '', 'args': const <String>[]};
  }
}
