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
    ..addCommand(_DocsCommand())
    ..addCommand(_CheckCommand())
    ..addCommand(_RegenerateCommand())
    ..addCommand(_UiCommand())
    ..addCommand(_McpCommand())
    ..addCommand(_AuditCommand())
    ..addCommand(_EvalCommand())
    ..addCommand(_LinkCommand())
    ..addCommand(_UnlinkCommand())
    ..addCommand(_WatchCommand())
    ..addCommand(_GatewayCommand())
    ..addCommand(_ExportOpenApiCommand())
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
      ..addFlag(
        'auto-ai',
        help: 'Automatically invoke AI discovery when GEMINI_API_KEY is set and deterministic scanners find only baseline inspection tools.',
        negatable: false,
      )
      ..addFlag(
        'save-rules',
        help: 'Persist AI-discovered operations into <project>/.dev-mcp/rules.yaml.',
        negatable: false,
      )
      ..addOption(
        'gemini-key',
        help: 'Gemini API key for --ai-discover / --auto-ai (or set GEMINI_API_KEY).',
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

      final aiDiscover = argResults!['ai-discover'] as bool;
      final autoAi = argResults!['auto-ai'] as bool;
      final key = (argResults!['gemini-key'] as String?)?.trim() ??
          Platform.environment['GEMINI_API_KEY'] ??
          '';
      final aiService = AiDiscoveryService();

      if (aiDiscover || (autoAi && key.isNotEmpty && aiService.needsAiFallback(report))) {
        if (key.isEmpty) {
          stderr.writeln(
            'Error: --ai-discover requires --gemini-key or GEMINI_API_KEY.',
          );
          return 64;
        }
        stdout.writeln('Running secret-safe AI discovery...');
        report = await aiService.discover(
          rootDir: Directory(p.normalize(p.absolute(scanPath))),
          baseReport: report,
          geminiApiKey: key,
        );
        if (argResults!['save-rules'] as bool) {
          final aiOps = report.operations
              .where((o) => o.source == OperationSource.aiDiscovery)
              .toList();
          if (aiOps.isNotEmpty) {
            final rulesFile = RulesFileManager().upsertOperations(
              projectPath: p.normalize(p.absolute(scanPath)),
              operations: aiOps,
            );
            stdout.writeln('Saved ${aiOps.length} discovered rules to ${rulesFile.path}');
          }
        }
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
      ..addFlag(
        'enable-all-http',
        help: 'Enable all HTTP endpoints (read, write, destructive with confirm guards) while keeping mutating CLI scripts disabled.',
        negatable: false,
      )
      ..addFlag('grouped', help: 'Expose grouped workflow tools instead of per-endpoint tools.', negatable: false)
      ..addFlag('lazy-tools', help: 'Expose 3 constant-overhead lazy discovery tools (search_tools, get_tool_schema, invoke_tool).', negatable: false)
      ..addFlag('write-docs', help: 'Write commit-safe portable docs/MCP.md outside .dev-mcp/.', negatable: false)
      ..addFlag('update-readme', help: 'Insert/update an idempotent MCP pointer block in README.md.', negatable: false)
      ..addOption('profile', help: 'Optional capability profile (e.g. coding-agent to include git_changed, test_affected, app_start/logs/stop, verify_live_contract).')
      ..addFlag(
        'ai-discover',
        help: 'Use Gemini AI discovery fallback before generating.',
        negatable: false,
      )
      ..addFlag(
        'auto-ai',
        help: 'Automatically invoke AI discovery when GEMINI_API_KEY is set and no executable tools were found.',
        negatable: false,
      )
      ..addFlag(
        'save-rules',
        help: 'Persist AI-discovered operations into <project>/.dev-mcp/rules.yaml.',
        negatable: false,
      )
      ..addOption(
        'gemini-key',
        help: 'Gemini API key for --ai-discover / --auto-ai (or set GEMINI_API_KEY).',
      );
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

    final aiDiscover = argResults!['ai-discover'] as bool;
    final autoAi = argResults!['auto-ai'] as bool;
    final key = (argResults!['gemini-key'] as String?)?.trim() ??
        Platform.environment['GEMINI_API_KEY'] ??
        '';
    final aiService = AiDiscoveryService();

    if (reportOption == null &&
        (aiDiscover || (autoAi && key.isNotEmpty && aiService.needsAiFallback(report)))) {
      if (key.isEmpty) {
        stderr.writeln(
          'Error: --ai-discover requires --gemini-key or GEMINI_API_KEY.',
        );
        return 64;
      }
      stdout.writeln('Running secret-safe AI discovery...');
      report = await aiService.discover(
        rootDir: Directory(p.normalize(p.absolute(path))),
        baseReport: report,
        geminiApiKey: key,
      );
      if (argResults!['save-rules'] as bool) {
        final aiOps = report.operations
            .where((o) => o.source == OperationSource.aiDiscovery)
            .toList();
        if (aiOps.isNotEmpty) {
          RulesFileManager().upsertOperations(
            projectPath: p.normalize(p.absolute(path)),
            operations: aiOps,
          );
        }
      }
    }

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
    if (argResults!['enable-all-http'] as bool) {
      const httpMethods = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'};
      report = report.copyWith(
        operations: report.operations.map((op) {
          final isHttp = !op.path.startsWith('cli://') &&
              !op.path.startsWith('inspect://') &&
              !op.path.startsWith('query://') &&
              httpMethods.contains(op.method.toUpperCase());
          if (isHttp) {
            return op.copyWith(
              enabled: true,
              requiresConfirmation: op.safety == OperationSafety.destructive
                  ? true
                  : op.requiresConfirmation,
            );
          }
          return op.copyWith(enabled: op.safety == OperationSafety.readOnly);
        }).toList(),
      );
    }
    if (argResults!['grouped'] as bool) {
      report = report.copyWith(useGroupedTools: true);
    }
    if (argResults!['lazy-tools'] as bool) {
      report = report.copyWith(useLazyTools: true);
    }
    final profileOpt = (argResults!['profile'] as String?)?.trim().toLowerCase() ?? '';
    if (profileOpt == 'coding-agent') {
      report = DevLoopProfileBuilder().apply(report, enable: true);
    }

    final artifacts = McpServerGenerator().generate(
      report,
      outputDir: argResults!['out'] as String?,
    );

    if (argResults!['write-docs'] as bool) {
      final docsFile = McpDocsGenerator().writeDocs(report);
      stdout.writeln('  Docs:       ${docsFile.path}');
    }
    if (argResults!['update-readme'] as bool) {
      final readmeFile = McpDocsGenerator().updateReadme(report);
      if (readmeFile != null) {
        stdout.writeln('  README:     ${readmeFile.path} (updated)');
      }
    }

    _printCapabilitySummary(report);
    stdout.writeln('\nGenerated MCP server at: ${artifacts.outputDir}');
    stdout.writeln('  Server:     ${artifacts.serverFile}');
    stdout.writeln('  Smoke test: ${artifacts.smokeTestFile}');
    stdout.writeln('  Agent guide:${p.join(artifacts.outputDir, 'AGENTS.md')}');
    stdout.writeln('  Configs:    ${p.join(artifacts.outputDir, 'configs')}');
    return 0;
  }
}

class _DocsCommand extends Command<int> {
  _DocsCommand() {
    argParser
      ..addOption('report', help: 'Path to an existing capability-report.json.')
      ..addOption('out', abbr: 'o', help: 'Output Markdown path (default: <project>/docs/MCP.md).')
      ..addFlag('update-readme', help: 'Insert/update an idempotent MCP pointer block in README.md.', negatable: false);
  }

  @override
  String get name => 'docs';

  @override
  String get description => 'Generate portable, commit-safe docs/MCP.md for a project.';

  @override
  Future<int> run() async {
    final path = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final reportOption = argResults!['report'] as String?;
    final outOption = argResults!['out'] as String?;

    final defaultReport = File(p.join(p.normalize(p.absolute(path)), '.dev-mcp', 'capability-report.json'));
    final CapabilityReport report;
    if (reportOption != null) {
      report = CapabilityReport.fromJson(
        jsonDecode(File(reportOption).readAsStringSync()) as Map<String, dynamic>,
      );
    } else if (defaultReport.existsSync()) {
      report = CapabilityReport.fromJson(
        jsonDecode(defaultReport.readAsStringSync()) as Map<String, dynamic>,
      );
    } else {
      report = ProjectScanner().scan(path);
    }

    final gen = McpDocsGenerator();
    final docsFile = gen.writeDocs(report, outPath: outOption);
    stdout.writeln('Generated MCP docs: ${docsFile.path}');
    if (argResults!['update-readme'] as bool) {
      final relDocs = p.relative(docsFile.path, from: report.projectPath).replaceAll('\\', '/');
      final readme = gen.updateReadme(report, docsRelativePath: relDocs);
      if (readme != null) {
        stdout.writeln('Updated README pointer: ${readme.path}');
      }
    }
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

class _McpCommand extends Command<int> {
  @override
  String get name => 'mcp';

  @override
  String get description =>
      'Run dev-mcp itself as a Meta-MCP stdio server for AI coding agents.';

  @override
  Future<int> run() async {
    final defaultPath = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final server = MetaMcpServer(defaultProjectPath: defaultPath);
    await server.serveStdio();
    return 0;
  }
}

class _AuditCommand extends Command<int> {
  _AuditCommand() {
    argParser
      ..addFlag('json', help: 'Print raw JSON audit report.', negatable: false)
      ..addFlag(
        'strict',
        help: 'Exit non-zero on medium as well as high severity findings.',
        negatable: false,
      );
  }

  @override
  String get name => 'audit';

  @override
  String get description =>
      'Security and agent-ergonomics audit for any MCP server (directory, HTTP URL, or stdio command).';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    final runner = McpAuditRunner();
    late final McpAuditReport report;

    if (rest.isEmpty || (rest.length == 1 && Directory(rest.first).existsSync())) {
      final dirPath = rest.isEmpty ? '.' : rest.first;
      final absDir = p.normalize(p.absolute(dirPath));
      final serverFile = File(p.join(absDir, '.dev-mcp', 'bin', 'server.dart'));
      if (!serverFile.existsSync()) {
        stderr.writeln('No generated MCP server found at ${serverFile.path}. Pass a command or HTTP URL.');
        return 2;
      }
      report = await runner.auditStdio(
        executable: resolveDartExecutable(),
        args: ['run', serverFile.path],
        workingDirectory: p.join(absDir, '.dev-mcp'),
      );
    } else if (rest.length == 1 &&
        (rest.first.startsWith('http://') || rest.first.startsWith('https://'))) {
      report = await runner.auditHttp(Uri.parse(rest.first));
    } else {
      final cmdParts = rest.length == 1 && rest.first.contains(' ')
          ? rest.first.trim().split(RegExp(r'\s+'))
          : rest;
      report = await runner.auditStdio(
        executable: cmdParts.first,
        args: cmdParts.skip(1).toList(),
      );
    }

    if (argResults!['json'] as bool) {
      stdout.writeln(const JsonEncoder.withIndent('  ').convert(report.toJson()));
    } else {
      stdout.writeln('MCP Audit: ${report.serverName} (protocol ${report.protocolVersion})');
      stdout.writeln(
        'Score: ${report.score}/100 | Tools: ${report.toolCount} (~${report.estimatedTokens} tokens) | Resources: ${report.resourceCount} | Prompts: ${report.promptCount}',
      );
      if (report.findings.isEmpty) {
        stdout.writeln('No findings — server follows MCP safety and annotation best practices.');
      } else {
        stdout.writeln('');
        for (final f in report.findings) {
          final tag = '[${f.severity.name.toUpperCase()}]'.padRight(8);
          stdout.writeln('  $tag ${f.code}: ${f.message}');
          if (f.recommendation.isNotEmpty) {
            stdout.writeln('           -> ${f.recommendation}');
          }
        }
      }
    }

    final strict = argResults!['strict'] as bool;
    if (report.hasHighSeverity || (strict && report.hasMediumOrHigher)) {
      return 1;
    }
    return 0;
  }
}

class _EvalCommand extends Command<int> {
  _EvalCommand() {
    argParser
      ..addOption('modes', defaultsTo: 'flat,grouped,lazy', help: 'Comma-separated modes to benchmark.')
      ..addOption('gemini-key', help: 'Optional Gemini API key (or GEMINI_API_KEY).')
      ..addFlag('json', help: 'Print raw JSON eval output.', negatable: false);
  }

  @override
  String get name => 'eval';

  @override
  String get description =>
      'Benchmark tool-selection accuracy and token cost across flat, grouped, and lazy modes.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final absDir = p.normalize(p.absolute(target));
    final report = ProjectScanner().scan(absDir);
    final modes = (argResults!['modes'] as String)
        .split(',')
        .map((m) => m.trim())
        .where((m) => m.isNotEmpty)
        .toList();
    final key = (argResults!['gemini-key'] as String?)?.trim() ??
        Platform.environment['GEMINI_API_KEY'];

    final res = await EvalRunner().evaluate(
      report: report,
      modes: modes,
      geminiApiKey: key,
    );

    if (argResults!['json'] as bool) {
      stdout.writeln(const JsonEncoder.withIndent('  ').convert(res));
      return 0;
    }

    stdout.writeln('MCP Eval for ${report.projectName} (${res['usingGemini'] == true ? 'Gemini' : 'Deterministic'}):');
    final modeMap = Map<String, dynamic>.from(res['results'] as Map);
    for (final entry in modeMap.entries) {
      final m = Map<String, dynamic>.from(entry.value as Map);
      stdout.writeln(
        '  ${entry.key.padRight(8)} -> ${m['passedCases']}/${m['totalCases']} passed (${m['accuracyPercent']}%) | ${m['toolCount']} tools (~${m['estimatedTokens']} tokens)',
      );
    }
    return 0;
  }
}

class _LinkCommand extends Command<int> {
  _LinkCommand() {
    argParser
      ..addOption('client', abbr: 'c', defaultsTo: 'cursor', help: 'IDE/client: cursor, vscode, claude, antigravity.')
      ..addOption('config', help: 'Optional custom config file path.')
      ..addOption('mcp-dir', help: 'Generated .dev-mcp directory.')
      ..addFlag('meta', help: 'Also link dev-mcp-control-plane (`dev-mcp mcp`).', negatable: false)
      ..addFlag('dry-run', help: 'Preview target config without writing.', negatable: false);
  }

  @override
  String get name => 'link';

  @override
  String get description => 'Automatically install the generated MCP server into Cursor, VS Code, Claude, or Antigravity.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final result = IdeLinker().link(
      client: argResults!['client'] as String,
      projectPath: target,
      mcpDir: argResults!['mcp-dir'] as String?,
      customConfigPath: argResults!['config'] as String?,
      includeMetaMcp: argResults!['meta'] as bool,
      dryRun: argResults!['dry-run'] as bool,
    );
    stdout.writeln(
      '${result.dryRun ? '[DRY RUN] ' : ''}Linked "${result.serverKey}" for ${result.client} -> ${result.configPath}',
    );
    if (result.backupPath != null) {
      stdout.writeln('  Backup saved at: ${result.backupPath}');
    }
    return 0;
  }
}

class _UnlinkCommand extends Command<int> {
  _UnlinkCommand() {
    argParser
      ..addOption('client', abbr: 'c', defaultsTo: 'cursor', help: 'IDE/client: cursor, vscode, claude, antigravity.')
      ..addOption('config', help: 'Optional custom config file path.')
      ..addFlag('dry-run', help: 'Preview removal without writing.', negatable: false);
  }

  @override
  String get name => 'unlink';

  @override
  String get description => 'Remove the generated MCP server entry from an IDE/client config.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final result = IdeLinker().unlink(
      client: argResults!['client'] as String,
      projectPath: target,
      customConfigPath: argResults!['config'] as String?,
      dryRun: argResults!['dry-run'] as bool,
    );
    stdout.writeln(
      '${result.dryRun ? '[DRY RUN] ' : ''}${result.action} "${result.serverKey}" (${result.configPath})',
    );
    return 0;
  }
}

class _WatchCommand extends Command<int> {
  _WatchCommand() {
    argParser
      ..addOption('mcp-dir', help: 'Existing .dev-mcp directory.')
      ..addOption('interval', defaultsTo: '1500', help: 'Poll interval in milliseconds.');
  }

  @override
  String get name => 'watch';

  @override
  String get description =>
      'Watch a project for route/script/rules changes and auto-regenerate .dev-mcp/.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final intervalMs = int.tryParse(argResults!['interval'] as String) ?? 1500;
    final watcher = ProjectWatcher();
    stdout.writeln('Watching $target every ${intervalMs}ms (Ctrl+C to stop)...');
    await watcher.watchLoop(
      projectPath: target,
      mcpDir: argResults!['mcp-dir'] as String?,
      interval: Duration(milliseconds: intervalMs.clamp(250, 60000)),
      onTick: (tick) {
        if (tick.regenerated) {
          stdout.writeln(
            '[${DateTime.now().toIso8601String()}] Regenerated ${tick.outputDir} (${tick.operationCount} operations)',
          );
        }
      },
    );
    return 0;
  }
}

class _GatewayCommand extends Command<int> {
  _GatewayCommand() {
    argParser
      ..addOption('config', abbr: 'c', help: 'Path to gateway.yaml (defaults to .dev-mcp/gateway.yaml).')
      ..addOption('repos', help: 'Comma-separated list of alias=path or path entries.')
      ..addFlag('auto-generate', defaultsTo: true, help: 'Auto-generate .dev-mcp/ for repos missing a server.');
  }

  @override
  String get name => 'gateway';

  @override
  String get description =>
      'Aggregate multiple repositories into one unified stdio MCP gateway.';

  @override
  Future<int> run() async {
    final reposArg = (argResults!['repos'] as String?)?.trim() ?? '';
    final entries = <GatewayRepoEntry>[];

    if (reposArg.isNotEmpty) {
      for (final raw in reposArg.split(',')) {
        final item = raw.trim();
        if (item.isEmpty) continue;
        if (item.contains('=')) {
          final idx = item.indexOf('=');
          entries.add(
            GatewayRepoEntry(
              alias: toSnakeCase(item.substring(0, idx)),
              projectPath: item.substring(idx + 1).trim(),
            ),
          );
        } else {
          entries.add(
            GatewayRepoEntry(
              alias: toSnakeCase(p.basename(p.absolute(item))),
              projectPath: item,
            ),
          );
        }
      }
    } else {
      final cfgPath = (argResults!['config'] as String?)?.trim() ??
          p.join(Directory.current.path, '.dev-mcp', 'gateway.yaml');
      final cfgFile = File(cfgPath);
      if (!cfgFile.existsSync()) {
        stderr.writeln('Pass --repos alias=path,... or create $cfgPath.');
        return 64;
      }
      entries.addAll(WorkspaceGateway.loadConfig(cfgFile));
    }

    final gateway = WorkspaceGateway();
    await gateway.start(
      entries,
      autoGenerate: argResults!['auto-generate'] as bool,
    );
    try {
      await gateway.serveStdio();
    } finally {
      await gateway.stop();
    }
    return 0;
  }
}

class _ExportOpenApiCommand extends Command<int> {
  _ExportOpenApiCommand() {
    argParser
      ..addOption('out', abbr: 'o', help: 'Output OpenAPI YAML file (defaults to <project>/openapi.generated.yaml).')
      ..addFlag('stdout', help: 'Print OpenAPI YAML to stdout instead of writing a file.', negatable: false);
  }

  @override
  String get name => 'export-openapi';

  @override
  String get description =>
      'Export discovered HTTP routes from any codebase to an OpenAPI 3.0.3 YAML spec.';

  @override
  Future<int> run() async {
    final target = argResults!.rest.isNotEmpty ? argResults!.rest.first : '.';
    final absDir = p.normalize(p.absolute(target));
    final report = ProjectScanner().scan(absDir);
    final yaml = OpenApiExporter().toYaml(report);

    if (argResults!['stdout'] as bool) {
      stdout.write(yaml);
      return 0;
    }

    final outPath = (argResults!['out'] as String?)?.trim();
    final targetFile = File(
      outPath != null && outPath.isNotEmpty
          ? p.normalize(p.absolute(outPath))
          : p.join(absDir, 'openapi.generated.yaml'),
    );
    targetFile.parent.createSync(recursive: true);
    targetFile.writeAsStringSync(yaml);
    stdout.writeln('Exported OpenAPI spec -> ${targetFile.path}');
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
