import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;

import 'package:dev_mcp_cli/dev_mcp_cli.dart';

Future<void> main(List<String> arguments) async {
  final runner = CommandRunner<int>(
    'dev-mcp',
    'Scan a project, inspect its Capability Report, and generate a safe MCP server.',
  )
    ..addCommand(_ScanCommand())
    ..addCommand(_InitCommand())
    ..addCommand(_GenerateCommand())
    ..addCommand(_CheckCommand())
    ..addCommand(_RegenerateCommand())
    ..addCommand(_UiCommand())
    ..addCommand(_DoctorCommand())
    ..addCommand(_BuildCommand());

  try {
    final code = await runner.run(arguments) ?? 0;
    if (code != 0) exit(code);
  } on UsageException catch (e) {
    stderr.writeln(e);
    exit(64);
  }
}

class _ScanCommand extends Command<int> {
  _ScanCommand() {
    argParser
      ..addOption('out', abbr: 'o', help: 'Write capability-report JSON to this file.')
      ..addFlag('json', help: 'Print raw JSON instead of summary.', negatable: false)
      ..addFlag(
        'ai-discover',
        help: 'Use Gemini AI discovery fallback on a secret-safe project snapshot.',
        negatable: false,
      )
      ..addOption(
        'gemini-key',
        help: 'Gemini API key for --ai-discover (or set GEMINI_API_KEY).',
      );
  }

  @override
  String get name => 'scan';

  @override
  String get description => 'Scan a project and print its Capability Report.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    Directory? tempClone;
    try {
      var scanPath = target;
      if (isGitRepoUrl(target)) {
        stdout.writeln('Cloning $target...');
        tempClone = await cloneGitRepo(target);
        scanPath = tempClone.path;
      }
      var report = ProjectScanner().scan(scanPath);

      if (argResults!['ai-discover'] as bool) {
        final key = (argResults!['gemini-key'] as String?)?.trim() ??
            Platform.environment['GEMINI_API_KEY'] ??
            '';
        if (key.isEmpty) {
          stderr.writeln(
            'Error: --ai-discover requires --gemini-key or GEMINI_API_KEY.',
          );
          return 64;
        }
        stdout.writeln('Running secret-safe AI discovery...');
        report = await AiDiscoveryService().discover(
          rootDir: Directory(p.normalize(p.absolute(scanPath))),
          baseReport: report,
          geminiApiKey: key,
        );
      }

      final outPath = argResults!['out'] as String?;
      if (outPath != null && outPath.isNotEmpty) {
        File(outPath)
          ..createSync(recursive: true)
          ..writeAsStringSync(report.toPrettyJson());
      }

      if (argResults!['json'] as bool) {
        stdout.writeln(report.toPrettyJson());
        return 0;
      }

      _printCapabilitySummary(report);
      return 0;
    } finally {
      if (tempClone != null && tempClone.existsSync()) {
        tempClone.deleteSync(recursive: true);
      }
    }
  }
}

class _InitCommand extends Command<int> {
  _InitCommand() {
    argParser
      ..addOption(
        'template',
        abbr: 't',
        help:
            'Structure template ID (e.g. flutter-melos-monorepo, flutter-feature-first, non-invasive-rules).',
      )
      ..addFlag(
        'list',
        abbr: 'l',
        help: 'List suggested structure templates for the project without writing files.',
        negatable: false,
      )
      ..addFlag(
        'dry-run',
        help: 'Preview files to create/skip without modifying disk.',
        negatable: false,
      )
      ..addFlag(
        'generate',
        help: 'Also generate the MCP server right after scaffolding.',
        negatable: false,
      );
  }

  @override
  String get name => 'init';

  @override
  String get description =>
      'Suggest and safely scaffold an MCP-ready project structure or non-invasive rules adapter.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final absPath = p.normalize(p.absolute(target));
    final dir = Directory(absPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final profile = StackDetector().detect(dir);
    final suggestions = profile.suggestions;

    if (argResults!['list'] as bool) {
      stdout.writeln('Detected stacks: ${profile.detectedStacks.isEmpty ? 'None' : profile.detectedStacks.join(', ')}');
      stdout.writeln('Suggested structures:');
      for (final s in suggestions) {
        final badges = [
          if (s.recommended) 'RECOMMENDED',
          if (s.isNonInvasive) 'NON-INVASIVE',
        ].join(', ');
        stdout.writeln('  - ${s.id}${badges.isNotEmpty ? ' [$badges]' : ''}: ${s.title}');
        stdout.writeln('    ${s.description}');
        stdout.writeln('    Unlocks: ${s.unlocksSummary}');
      }
      return 0;
    }

    var templateId = (argResults!['template'] as String?)?.trim() ?? '';
    if (templateId.isEmpty) {
      final recommended = suggestions.where((s) => s.recommended).toList();
      templateId = recommended.isNotEmpty
          ? recommended.first.id
          : (suggestions.isNotEmpty ? suggestions.first.id : 'non-invasive-rules');
      stdout.writeln('No --template specified; selected "$templateId".');
    }

    final scaffolder = StructureScaffolder();
    final plan = scaffolder.preview(absPath, templateId);
    stdout.writeln('Structure plan for "$templateId" in $absPath:');
    for (final file in plan.files) {
      final tag = file.willCreate ? '[CREATE]' : '[SKIP]  ';
      stdout.writeln('  $tag ${file.relativePath} — ${file.description}');
    }

    if (argResults!['dry-run'] as bool) {
      stdout.writeln('\nDry run complete (${plan.createCount} to create, ${plan.skipCount} skipped).');
      return 0;
    }

    final applied = scaffolder.apply(absPath, templateId);
    stdout.writeln(
      '\nApplied "$templateId" (${applied.plan.createCount} created, ${applied.plan.skipCount} existing skipped).',
    );
    _printCapabilitySummary(applied.report);

    if (argResults!['generate'] as bool) {
      final artifacts = McpServerGenerator().generate(applied.report);
      stdout.writeln('\nGenerated MCP server at: ${artifacts.outputDir}');
    }
    return 0;
  }
}

class _GenerateCommand extends Command<int> {
  _GenerateCommand() {
    argParser
      ..addOption('out', abbr: 'o', help: 'Output directory (default: <project>/.dev-mcp).')
      ..addOption('report', help: 'Use an existing capability-report.json instead of scanning fresh.')
      ..addFlag('include-write', help: 'Also enable write operations by default.', negatable: false)
      ..addFlag('grouped', help: 'Expose grouped workflow tools instead of per-endpoint tools.', negatable: false);
  }

  @override
  String get name => 'generate';

  @override
  String get description => 'Generate an MCP server, smoke test, and IDE configs.';

  @override
  Future<int> run() async {
    final path = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final reportOption = argResults!['report'] as String?;

    var report = reportOption != null
        ? CapabilityReport.fromJson(
            jsonDecode(File(reportOption).readAsStringSync()) as Map<String, dynamic>,
          )
        : ProjectScanner().scan(path);

    if (argResults!['include-write'] as bool) {
      report = report.copyWith(
        operations: report.operations
            .map(
              (op) => op.safety == OperationSafety.write
                  ? op.copyWith(enabled: true)
                  : op,
            )
            .toList(),
      );
    }
    if (argResults!['grouped'] as bool) {
      report = report.copyWith(useGroupedTools: true);
    }

    final artifacts = McpServerGenerator().generate(
      report,
      outputDir: argResults!['out'] as String?,
    );

    _printCapabilitySummary(report);
    stdout.writeln('\nGenerated MCP server at: ${artifacts.outputDir}');
    stdout.writeln('  Server:     ${artifacts.serverFile}');
    stdout.writeln('  Smoke test: ${artifacts.smokeTestFile}');
    stdout.writeln('  Configs:    ${p.join(artifacts.outputDir, 'configs')}');
    return 0;
  }
}

class _CheckCommand extends Command<int> {
  _CheckCommand() {
    argParser.addOption('mcp-dir', help: 'Directory containing capability-report.lock.json.');
  }

  @override
  String get name => 'check';

  @override
  String get description => 'Detect API drift between the codebase and the generated MCP server.';

  @override
  Future<int> run() async {
    final path = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final absPath = p.normalize(p.absolute(path));
    final mcpDir = (argResults!['mcp-dir'] as String?) ?? p.join(absPath, '.dev-mcp');
    final lockFile = File(p.join(mcpDir, 'capability-report.lock.json'));

    if (!lockFile.existsSync()) {
      stderr.writeln('No lock file found at ${lockFile.path}. Run `dev-mcp generate` first.');
      return 2;
    }

    final locked = CapabilityReport.fromJson(
      jsonDecode(lockFile.readAsStringSync()) as Map<String, dynamic>,
    );
    final current = ProjectScanner().scan(absPath, existingReport: locked);
    final drift = DriftDetector().compare(locked: locked, current: current);

    if (!drift.hasDrift) {
      stdout.writeln('No drift detected (${current.operations.length} operations match lock).');
      return 0;
    }

    stdout.writeln('Drift detected!');
    for (final op in drift.added) {
      stdout.writeln('  + ADDED    ${op.method} ${op.path} (${op.safety.label})');
    }
    for (final op in drift.removed) {
      stdout.writeln('  - REMOVED  ${op.method} ${op.path}');
    }
    for (final mod in drift.modified) {
      stdout.writeln('  ~ MODIFIED ${mod.current.method} ${mod.current.path}: ${mod.reasons.join(', ')}');
    }
    return 1;
  }
}

class _RegenerateCommand extends Command<int> {
  _RegenerateCommand() {
    argParser.addOption('mcp-dir', help: 'Existing .dev-mcp directory to preserve toggles from.');
  }

  @override
  String get name => 'regenerate';

  @override
  String get description => 'Re-scan project, preserve enabled toggles/descriptions, and regenerate.';

  @override
  Future<int> run() async {
    final path = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final absPath = p.normalize(p.absolute(path));
    final mcpDir = (argResults!['mcp-dir'] as String?) ?? p.join(absPath, '.dev-mcp');
    final reportFile = File(p.join(mcpDir, 'capability-report.json'));

    CapabilityReport? existing;
    if (reportFile.existsSync()) {
      existing = CapabilityReport.fromJson(
        jsonDecode(reportFile.readAsStringSync()) as Map<String, dynamic>,
      );
    }

    final refreshed = ProjectScanner().scan(absPath, existingReport: existing);
    final artifacts = McpServerGenerator().generate(refreshed, outputDir: mcpDir);
    _printCapabilitySummary(refreshed);
    stdout.writeln('Regenerated MCP server at: ${artifacts.outputDir}');
    return 0;
  }
}

class _UiCommand extends Command<int> {
  _UiCommand() {
    argParser
      ..addOption('port', abbr: 'p', defaultsTo: '4173', help: 'Port for the local UI & API server.')
      ..addOption('web-dir', help: 'Path to built Flutter Web directory.')
      ..addFlag('no-open', help: 'Do not automatically open the browser.', negatable: false);
  }

  @override
  String get name => 'ui';

  @override
  String get description => 'Start the Flutter Web Capability Report & Inspector UI on localhost.';

  @override
  Future<int> run() async {
    final path = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final port = int.tryParse(argResults!['port'] as String) ?? 4173;
    final webDir = argResults!['web-dir'] as String?;
    final noOpen = argResults!['no-open'] as bool;

    final server = UiServer(
      initialProjectPath: path,
      webBuildDir: webDir,
    );
    await server.start(port: port);
    final url = 'http://127.0.0.1:${server.port}';
    stdout.writeln('dev-mcp UI server listening at $url');

    if (!noOpen) {
      unawaited(openUrlInBrowser(url));
    }

    final completer = Completer<void>();
    ProcessSignal.sigint.watch().listen((_) async {
      await server.stop();
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    return 0;
  }
}

class _DoctorCommand extends Command<int> {
  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Verify required & optional tools across macOS, Linux, and Windows.';

  @override
  Future<int> run() async {
    stdout.writeln('dev-mcp doctor (${Platform.operatingSystem} / ${Platform.operatingSystemVersion})');
    stdout.writeln('');

    var missingRequired = false;

    Future<bool> checkBin(String bin, List<String> args, {required bool requiredTool, required String note}) async {
      try {
        final res = await Process.run(bin, args, runInShell: Platform.isWindows);
        if (res.exitCode == 0) {
          final firstLine = res.stdout.toString().trim().split('\n').first;
          stdout.writeln('  [OK]  $bin ($firstLine)');
          return true;
        }
      } catch (_) {}
      final tag = requiredTool ? '[MISS]' : '[OPT] ';
      stdout.writeln('  $tag $bin — $note');
      if (requiredTool) missingRequired = true;
      return false;
    }

    await checkBin(
      resolveDartExecutable(),
      ['--version'],
      requiredTool: true,
      note: 'Required. Install Dart SDK: https://dart.dev/get-dart',
    );
    await checkBin(
      'git',
      ['--version'],
      requiredTool: false,
      note: 'Needed for scanning GitHub/Git repository URLs.',
    );
    await checkBin(
      'flutter',
      ['--version'],
      requiredTool: false,
      note: 'Only needed if modifying/rebuilding apps/dev_mcp_web.',
    );
    await checkBin(
      'docker',
      ['--version'],
      requiredTool: false,
      note: 'Optional: for containerizing generated MCP servers.',
    );

    final webIndex = File(p.join(Directory.current.path, 'apps', 'dev_mcp_web', 'build', 'web', 'index.html'));
    if (webIndex.existsSync()) {
      stdout.writeln('  [OK]  Flutter Web bundle found at apps/dev_mcp_web/build/web');
    } else {
      stdout.writeln('  [WARN] Flutter Web bundle not found at apps/dev_mcp_web/build/web (run `flutter build web` in apps/dev_mcp_web)');
    }

    return missingRequired ? 1 : 0;
  }
}

class _BuildCommand extends Command<int> {
  _BuildCommand() {
    argParser.addOption('out', abbr: 'o', help: 'Output binary path.');
  }

  @override
  String get name => 'build';

  @override
  String get description => 'Compile dev-mcp into a standalone native executable.';

  @override
  Future<int> run() async {
    final defaultOut = p.join(
      Directory.current.path,
      'build',
      Platform.isWindows ? 'dev-mcp.exe' : 'dev-mcp',
    );
    final outPath = (argResults!['out'] as String?) ?? defaultOut;
    Directory(p.dirname(outPath)).createSync(recursive: true);
    final entryScript = p.join(
      Directory.current.path,
      'packages',
      'dev_mcp_cli',
      'bin',
      'dev_mcp.dart',
    );
    stdout.writeln('Compiling $entryScript -> $outPath...');
    final res = await Process.run(
      resolveDartExecutable(),
      ['compile', 'exe', entryScript, '-o', outPath],
    );
    stdout.write(res.stdout);
    stderr.write(res.stderr);
    return res.exitCode;
  }
}

void _printCapabilitySummary(CapabilityReport report) {
  final profile = report.profile;
  stdout.writeln('Project: ${report.projectName} (${report.projectPath})');
  stdout.writeln(
    'Stacks:  ${report.detectedStacks.isEmpty ? 'None detected' : report.detectedStacks.join(', ')}',
  );
  if (profile != null && profile.architectureHints.isNotEmpty) {
    stdout.writeln('Arch:    ${profile.architectureHints.join(', ')}');
  }
  if (profile != null && profile.packages.length > 1) {
    stdout.writeln(
      'Packages (${profile.packages.length}): ${profile.packages.map((e) => '${e.name} (${e.relativePath})').join(', ')}',
    );
  }
  stdout.writeln('Report:  ${report.summary.toHeadline()}');
  if (report.envRequirements.isNotEmpty) {
    final keys = report.envRequirements
        .map((e) => '${e.name}${e.isSecretLike ? ' [secret]' : ''}')
        .join(', ');
    stdout.writeln('Env keys (values never read): $keys');
  }
  if (profile != null && profile.configRequirements.isNotEmpty) {
    stdout.writeln('\nRequired Stack Configurations:');
    for (final req in profile.configRequirements) {
      final mark = req.satisfied ? '[OK]  ' : (req.required ? '[MISS]' : '[OPT] ');
      stdout.writeln('  $mark ${req.name} — ${req.details}');
    }
  }
  stdout.writeln('');
  for (final op in report.operations) {
    final mark = op.enabled ? '[x]' : '[ ]';
    stdout.writeln(
      '  $mark ${op.safety.label.padRight(11)} ${op.method.padRight(6)} ${op.path.padRight(24)} -> ${op.toolName}',
    );
  }
  if (profile != null &&
      (report.operations.isEmpty || profile.readinessNotes.isNotEmpty)) {
    for (final note in profile.readinessNotes) {
      stdout.writeln('Note: $note');
    }
    if (profile.suggestions.isNotEmpty) {
      stdout.writeln('\nSuggested Structures (run `dev-mcp init <path> --template <id>`):');
      for (final s in profile.suggestions) {
        final tag = s.recommended
            ? ' [recommended]'
            : (s.isNonInvasive ? ' [non-invasive]' : '');
        stdout.writeln('  * ${s.id}$tag — ${s.title}');
        stdout.writeln('    ${s.unlocksSummary}');
      }
    }
  }
}
