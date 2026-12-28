import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;

/// Result of a single watch-and-regenerate check pass.
class WatchTickResult {
  const WatchTickResult({
    required this.regenerated,
    required this.operationCount,
    this.drift,
    this.outputDir,
  });

  final bool regenerated;
  final int operationCount;
  final DriftReport? drift;
  final String? outputDir;
}

/// Watches a project directory for API/script/rules drift and automatically
/// regenerates `<project>/.dev-mcp/` while preserving user toggles & descriptions.
class ProjectWatcher {
  ProjectWatcher({
    ProjectScanner? scanner,
    DriftDetector? driftDetector,
    McpServerGenerator? generator,
  })  : _scanner = scanner ?? ProjectScanner(),
        _driftDetector = driftDetector ?? DriftDetector(),
        _generator = generator ?? McpServerGenerator();

  final ProjectScanner _scanner;
  final DriftDetector _driftDetector;
  final McpServerGenerator _generator;

  /// Checks once whether [projectPath] drifted from `<mcpDir>/capability-report.lock.json`
  /// (or has not been generated yet) and regenerates if needed.
  WatchTickResult checkAndRegenerateOnce(
    String projectPath, {
    String? mcpDir,
  }) {
    final absPath = p.normalize(p.absolute(projectPath));
    final effectiveMcpDir = mcpDir ?? p.join(absPath, '.dev-mcp');
    final reportFile = File(p.join(effectiveMcpDir, 'capability-report.json'));
    final lockFile = File(p.join(effectiveMcpDir, 'capability-report.lock.json'));

    CapabilityReport? existing;
    if (reportFile.existsSync()) {
      try {
        existing = CapabilityReport.fromJson(
          jsonDecode(reportFile.readAsStringSync()) as Map<String, dynamic>,
        );
      } catch (_) {}
    }

    final current = _scanner.scan(absPath, existingReport: existing);

    if (!lockFile.existsSync()) {
      final artifacts = _generator.generate(current, outputDir: effectiveMcpDir);
      return WatchTickResult(
        regenerated: true,
        operationCount: current.operations.length,
        outputDir: artifacts.outputDir,
      );
    }

    final locked = CapabilityReport.fromJson(
      jsonDecode(lockFile.readAsStringSync()) as Map<String, dynamic>,
    );
    final drift = _driftDetector.compare(locked: locked, current: current);

    if (!drift.hasDrift) {
      return WatchTickResult(
        regenerated: false,
        operationCount: current.operations.length,
        drift: drift,
        outputDir: effectiveMcpDir,
      );
    }

    final artifacts = _generator.generate(current, outputDir: effectiveMcpDir);
    return WatchTickResult(
      regenerated: true,
      operationCount: current.operations.length,
      drift: drift,
      outputDir: artifacts.outputDir,
    );
  }

  /// Periodically runs [checkAndRegenerateOnce] until [stop] or SIGINT.
  Future<void> watchLoop({
    required String projectPath,
    String? mcpDir,
    Duration interval = const Duration(milliseconds: 1500),
    void Function(WatchTickResult result)? onTick,
  }) async {
    final initial = checkAndRegenerateOnce(projectPath, mcpDir: mcpDir);
    onTick?.call(initial);

    final timer = Timer.periodic(interval, (_) {
      final tick = checkAndRegenerateOnce(projectPath, mcpDir: mcpDir);
      if (tick.regenerated) {
        onTick?.call(tick);
      }
    });

    final completer = Completer<void>();
    final sub = ProcessSignal.sigint.watch().listen((_) {
      timer.cancel();
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    await sub.cancel();
  }
}
