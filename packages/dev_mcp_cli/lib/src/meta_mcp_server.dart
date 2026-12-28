import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;

import 'eval_runner.dart';
import 'ide_linker.dart';
import 'mcp_auditor_runner.dart';
import 'runtime_utils.dart';

/// Runs `dev-mcp` itself as an MCP server over stdio so AI coding agents
/// (Claude Code, Cursor, VS Code, Antigravity) can inspect any codebase,
/// register custom `.dev-mcp/rules.yaml` operations, generate MCP servers,
/// check drift, and run smoke tests autonomously.
class MetaMcpServer {
  MetaMcpServer({
    String? defaultProjectPath,
    ProjectScanner? scanner,
    StructureScaffolder? scaffolder,
    McpServerGenerator? generator,
    DriftDetector? driftDetector,
    RulesFileManager? rulesManager,
    SafetyClassifier? safetyClassifier,
  })  : _defaultProjectPath = defaultProjectPath != null && defaultProjectPath.isNotEmpty
            ? p.normalize(p.absolute(defaultProjectPath))
            : p.normalize(Directory.current.path),
        _scanner = scanner ?? ProjectScanner(),
        _scaffolder = scaffolder ?? StructureScaffolder(),
        _generator = generator ?? McpServerGenerator(),
        _driftDetector = driftDetector ?? DriftDetector(),
        _rulesManager = rulesManager ?? RulesFileManager(),
        _safetyClassifier = safetyClassifier ?? SafetyClassifier();

  final String _defaultProjectPath;
  final ProjectScanner _scanner;
  final StructureScaffolder _scaffolder;
  final McpServerGenerator _generator;
  final DriftDetector _driftDetector;
  final RulesFileManager _rulesManager;
  final SafetyClassifier _safetyClassifier;

  static const String serverName = 'dev-mcp-control-plane';
  static const String serverVersion = '0.1.0';

  /// Starts the JSON-RPC stdio loop until stdin closes.
  Future<void> serveStdio() async {
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      try {
        final request = jsonDecode(line) as Map<String, dynamic>;
        final response = await handleJsonRpc(request);
        if (response != null) {
          stdout.writeln(jsonEncode(response));
        }
      } catch (e) {
        stdout.writeln(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32700, 'message': 'Parse error: $e'},
          }),
        );
      }
    }
  }

  /// Processes a single MCP JSON-RPC 2.0 request.
  Future<Map<String, dynamic>?> handleJsonRpc(
    Map<String, dynamic> request,
  ) async {
    final id = request['id'];
    final method = request['method'] as String? ?? '';
    final params = (request['params'] as Map<String, dynamic>?) ?? const {};

    switch (method) {
      case 'initialize':
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2024-11-05',
            'capabilities': {
              'tools': {'listChanged': false},
            },
            'serverInfo': {'name': serverName, 'version': serverVersion},
          },
        };
      case 'notifications/initialized':
        return null;
      case 'ping':
        return {'jsonrpc': '2.0', 'id': id, 'result': {}};
      case 'tools/list':
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': {'tools': toolDefinitions},
        };
      case 'tools/call':
        final name = params['name'] as String? ?? '';
        final args =
            Map<String, dynamic>.from((params['arguments'] as Map?) ?? const {});
        final result = await _dispatchTool(name, args);
        return {'jsonrpc': '2.0', 'id': id, 'result': result};
      default:
        return {
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32601, 'message': 'Method not found: $method'},
        };
    }
  }

  List<Map<String, dynamic>> get toolDefinitions => [
        {
          'name': 'scan_project',
          'description':
              'Scan any local codebase (including unstandardized or unsupported frameworks) and return its CapabilityReport, ProjectProfile, and secret-safe file overview.',
          'annotations': {
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {
                'type': 'string',
                'description': 'Target repository directory (defaults to current workspace).',
              },
            },
          },
        },
        {
          'name': 'scaffold_structure',
          'description':
              'Preview or safely apply a structure template (such as non-invasive-rules or openapi-starter) without overwriting existing files.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'templateId': {
                'type': 'string',
                'description': 'Template ID (e.g. non-invasive-rules, openapi-starter, flutter-melos-monorepo).',
              },
              'dryRun': {
                'type': 'boolean',
                'description': 'If true, only previews files to create/skip without writing.',
              },
            },
            'required': ['templateId'],
          },
        },
        {
          'name': 'register_custom_rule',
          'description':
              'Register or update an HTTP or CLI tool in <project>/.dev-mcp/rules.yaml, classify it with SafetyClassifier, and optionally regenerate the MCP server.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'kind': {
                'type': 'string',
                'enum': ['http', 'cli'],
                'description': 'Operation kind: http or cli.',
              },
              'toolName': {'type': 'string'},
              'summary': {'type': 'string'},
              'description': {'type': 'string'},
              'safety': {
                'type': 'string',
                'enum': ['readOnly', 'write', 'destructive'],
              },
              'method': {
                'type': 'string',
                'description': 'HTTP method when kind=http (GET, POST, PUT, PATCH, DELETE).',
              },
              'routePath': {
                'type': 'string',
                'description': 'HTTP route path when kind=http (e.g. /api/orders/:id).',
              },
              'executable': {
                'type': 'string',
                'description': 'Executable binary when kind=cli (e.g. python3, bash, make).',
              },
              'args': {
                'type': 'array',
                'items': {'type': 'string'},
                'description': 'Base CLI arguments when kind=cli.',
              },
              'workingDirectory': {'type': 'string'},
              'parameters': {
                'type': 'array',
                'items': {'type': 'object'},
              },
              'regenerate': {
                'type': 'boolean',
                'description': 'If true, immediately regenerates <project>/.dev-mcp/.',
              },
            },
            'required': ['kind', 'toolName'],
          },
        },
        {
          'name': 'generate_mcp_server',
          'description':
              'Generate a standalone MCP server, smoke test, AGENTS.md, and IDE configs in <project>/.dev-mcp/.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'includeWrite': {'type': 'boolean'},
              'grouped': {'type': 'boolean'},
              'lazyTools': {
                'type': 'boolean',
                'description': 'Expose 3 constant-overhead lazy discovery tools (search_tools, get_tool_schema, invoke_tool).',
              },
              'includeDevLoop': {
                'type': 'boolean',
                'description': 'Include coding-agent dev-loop tools (git_changed_packages, test_affected, app_start/logs/stop, verify_live_contract).',
              },
              'outputDir': {'type': 'string'},
            },
          },
        },
        {
          'name': 'scaffold_custom_handler',
          'description':
              'Create a preserved custom handler script under <project>/.dev-mcp/handlers/ and register it as kind=handler in .dev-mcp/rules.yaml.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'toolName': {'type': 'string'},
              'runtime': {
                'type': 'string',
                'enum': ['dart', 'python3', 'node', 'bash'],
              },
              'summary': {'type': 'string'},
              'description': {'type': 'string'},
              'safety': {
                'type': 'string',
                'enum': ['readOnly', 'write', 'destructive'],
              },
              'code': {
                'type': 'string',
                'description': 'Handler script source code (reads JSON from stdin, writes JSON/text to stdout).',
              },
              'regenerate': {'type': 'boolean'},
            },
            'required': ['toolName', 'code'],
          },
        },
        {
          'name': 'run_mcp_evals',
          'description':
              'Benchmark tool-selection accuracy and estimated token cost across flat, grouped, and lazy discovery modes.',
          'annotations': {
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'modes': {
                'type': 'array',
                'items': {'type': 'string'},
              },
            },
          },
        },
        {
          'name': 'check_mcp_drift',
          'description':
              'Check whether the codebase has drifted from <project>/.dev-mcp/capability-report.lock.json.',
          'annotations': {
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'mcpDir': {'type': 'string'},
            },
          },
        },
        {
          'name': 'run_mcp_smoke_test',
          'description':
              'Run <project>/.dev-mcp/test/smoke_test.dart and return pass/fail output.',
          'annotations': {
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'mcpDir': {'type': 'string'},
            },
          },
        },
        {
          'name': 'audit_mcp_server',
          'description':
              'Audit any generated or external MCP server (stdio command or HTTP URL) for unguarded destructive tools, missing annotations, prompt injection, and token bloat.',
          'annotations': {
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': true,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'url': {
                'type': 'string',
                'description': 'Optional HTTP MCP endpoint URL (e.g. http://127.0.0.1:3333/mcp).',
              },
              'command': {
                'type': 'string',
                'description': 'Optional stdio executable (e.g. python3, node).',
              },
              'args': {
                'type': 'array',
                'items': {'type': 'string'},
              },
            },
          },
        },
        {
          'name': 'export_openapi',
          'description':
              'Export scanned HTTP routes (from Express, FastAPI, Rails, Laravel, ASP.NET, Go, Rust, or .dev-mcp/rules.yaml) to an OpenAPI 3.0.3 YAML file.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'outFile': {'type': 'string'},
            },
          },
        },
        {
          'name': 'link_ide',
          'description':
              'Link the generated MCP server (and optionally dev-mcp-control-plane) into Cursor, VS Code, Claude Desktop, or Antigravity.',
          'annotations': {
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': {
            'type': 'object',
            'properties': {
              'path': {'type': 'string'},
              'client': {
                'type': 'string',
                'enum': ['cursor', 'vscode', 'claude', 'antigravity'],
              },
              'includeMetaMcp': {'type': 'boolean'},
              'dryRun': {'type': 'boolean'},
            },
            'required': ['client'],
          },
        },
      ];

  Future<Map<String, dynamic>> _dispatchTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    try {
      final targetPath = _resolveTargetPath(args['path']?.toString());
      switch (name) {
        case 'scan_project':
          final report = _scanner.scan(targetPath);
          final overview =
              UniversalFallbackScanner.collectSafeRepoOverview(Directory(targetPath));
          final onlyInspect =
              !report.operations.any((o) => o.method.toUpperCase() != 'INSPECT');
          return _ok({
            'report': report.toJson(),
            'overview': overview,
            'unstandardizedFallbackActive': onlyInspect,
          });

        case 'scaffold_structure':
          final templateId = args['templateId']?.toString().trim() ?? '';
          if (templateId.isEmpty) {
            return _error('Missing required parameter "templateId".');
          }
          if (args['dryRun'] == true) {
            final plan = _scaffolder.preview(targetPath, templateId);
            return _ok(plan.toJson());
          }
          final applied = _scaffolder.apply(targetPath, templateId);
          return _ok({
            'plan': applied.plan.toJson(),
            'report': applied.report.toJson(),
          });

        case 'register_custom_rule':
          return _handleRegisterCustomRule(targetPath, args);

        case 'scaffold_custom_handler':
          return _handleScaffoldCustomHandler(targetPath, args);

        case 'run_mcp_evals':
          final evalReport = _scanner.scan(targetPath);
          final modes = (args['modes'] as List<dynamic>? ?? const ['flat', 'grouped', 'lazy'])
              .map((e) => e.toString())
              .toList();
          final evalRes = await EvalRunner().evaluate(
            report: evalReport,
            modes: modes,
          );
          return _ok(evalRes);

        case 'export_openapi':
          final scanReport = _scanner.scan(targetPath);
          final yaml = OpenApiExporter().toYaml(scanReport);
          final outFile = args['outFile']?.toString().trim();
          String? writtenPath;
          if (outFile != null && outFile.isNotEmpty) {
            final target = File(
              p.isAbsolute(outFile) ? outFile : p.join(targetPath, outFile),
            );
            target.parent.createSync(recursive: true);
            target.writeAsStringSync(yaml);
            writtenPath = target.path;
          }
          return _ok({
            'yaml': yaml,
            if (writtenPath != null) 'writtenPath': writtenPath,
          });

        case 'link_ide':
          final client = args['client']?.toString().trim() ?? 'cursor';
          final linkRes = IdeLinker().link(
            client: client,
            projectPath: targetPath,
            includeMetaMcp: args['includeMetaMcp'] == true,
            dryRun: args['dryRun'] == true,
          );
          return _ok(linkRes.toJson());

        case 'generate_mcp_server':
          var report = _scanner.scan(targetPath);
          if (args['includeDevLoop'] == true) {
            report = DevLoopProfileBuilder().apply(report, enable: true);
          }
          if (args['includeWrite'] == true) {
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
          if (args['grouped'] == true) {
            report = report.copyWith(useGroupedTools: true);
          }
          if (args['lazyTools'] == true) {
            report = report.copyWith(useLazyTools: true);
          }
          final artifacts = _generator.generate(
            report,
            outputDir: args['outputDir']?.toString(),
          );
          return _ok({
            'artifacts': artifacts.toJson(),
            'agentsGuide': p.join(artifacts.outputDir, 'AGENTS.md'),
            'summary': report.summary.toHeadline(),
          });

        case 'check_mcp_drift':
          final mcpDir =
              args['mcpDir']?.toString() ?? p.join(targetPath, '.dev-mcp');
          final lockFile = File(p.join(mcpDir, 'capability-report.lock.json'));
          if (!lockFile.existsSync()) {
            return _error('No lock file found at ${lockFile.path}.');
          }
          final locked = CapabilityReport.fromJson(
            jsonDecode(lockFile.readAsStringSync()) as Map<String, dynamic>,
          );
          final current = _scanner.scan(targetPath, existingReport: locked);
          final drift = _driftDetector.compare(locked: locked, current: current);
          return _ok(drift.toJson());

        case 'run_mcp_smoke_test':
          final mcpDir =
              args['mcpDir']?.toString() ?? p.join(targetPath, '.dev-mcp');
          final smokeFile = File(p.join(mcpDir, 'test', 'smoke_test.dart'));
          if (!smokeFile.existsSync()) {
            return _error('No smoke test found at ${smokeFile.path}.');
          }
          final res = await Process.run(
            resolveDartExecutable(),
            ['run', smokeFile.path],
            workingDirectory: mcpDir,
          );
          return _ok({
            'passed': res.exitCode == 0,
            'exitCode': res.exitCode,
            'stdout': res.stdout.toString(),
            'stderr': res.stderr.toString(),
          });

        case 'audit_mcp_server':
          final auditRunner = McpAuditRunner();
          final url = args['url']?.toString().trim() ?? '';
          final cmd = args['command']?.toString().trim() ?? '';
          late final McpAuditReport auditReport;
          if (url.isNotEmpty) {
            auditReport = await auditRunner.auditHttp(Uri.parse(url));
          } else if (cmd.isNotEmpty) {
            final cmdArgs = (args['args'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .toList();
            auditReport = await auditRunner.auditStdio(
              executable: cmd,
              args: cmdArgs,
              workingDirectory: targetPath,
            );
          } else {
            final serverFile = File(p.join(targetPath, '.dev-mcp', 'bin', 'server.dart'));
            if (!serverFile.existsSync()) {
              return _error('No generated MCP server at ${serverFile.path}. Pass "url" or "command".');
            }
            auditReport = await auditRunner.auditStdio(
              executable: resolveDartExecutable(),
              args: ['run', serverFile.path],
              workingDirectory: p.join(targetPath, '.dev-mcp'),
            );
          }
          return _ok(auditReport.toJson());

        default:
          return _error('Unknown tool: $name');
      }
    } catch (e) {
      return _error(e.toString());
    }
  }

  Map<String, dynamic> _handleScaffoldCustomHandler(
    String targetPath,
    Map<String, dynamic> args,
  ) {
    final rawName = args['toolName']?.toString().trim() ?? '';
    final code = args['code']?.toString() ?? '';
    if (rawName.isEmpty || code.trim().isEmpty) {
      return _error('Missing required parameters "toolName" and "code".');
    }
    final toolName = toSnakeCase(rawName);
    final runtime = (args['runtime']?.toString() ?? 'dart').toLowerCase();
    final ext = switch (runtime) {
      'python3' || 'python' => '.py',
      'node' || 'js' => '.js',
      'bash' || 'sh' => '.sh',
      _ => '.dart',
    };
    final relHandler = '.dev-mcp/handlers/$toolName$ext';
    final handlerFile = File(p.join(targetPath, relHandler));
    handlerFile.parent.createSync(recursive: true);
    handlerFile.writeAsStringSync(code);

    final safety =
        OperationSafety.fromString(args['safety']?.toString() ?? 'write');
    final op = _safetyClassifier.classify(
      CapabilityOperation(
        id: 'rules_handler_$toolName',
        toolName: toolName,
        method: 'HANDLER',
        path: 'handler://rules/$toolName',
        summary: args['summary']?.toString() ?? 'Custom handler $toolName',
        description: args['description']?.toString() ?? 'Custom handler $toolName',
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
        sourceFile: '.dev-mcp/rules.yaml',
        sourceLine: 1,
        metadata: {
          'handler': relHandler,
          'runtime': runtime,
        },
      ),
    );

    final rulesFile = _rulesManager.upsertOperation(
      projectPath: targetPath,
      operation: op,
    );
    final rescanned = _scanner.scan(targetPath);
    GeneratedArtifacts? artifacts;
    if (args['regenerate'] == true) {
      artifacts = _generator.generate(rescanned);
    }

    return _ok({
      'handlerFile': handlerFile.path,
      'rulesFile': rulesFile.path,
      'registeredOperation': op.toJson(),
      if (artifacts != null) 'artifacts': artifacts.toJson(),
    });
  }

  Map<String, dynamic> _handleRegisterCustomRule(
    String targetPath,
    Map<String, dynamic> args,
  ) {
    final kind = (args['kind']?.toString() ?? 'cli').toLowerCase();
    final rawName = args['toolName']?.toString().trim() ?? '';
    if (rawName.isEmpty) {
      return _error('Missing required parameter "toolName".');
    }
    final toolName = toSnakeCase(rawName);
    final summary = args['summary']?.toString() ?? toolName;
    final description = args['description']?.toString() ?? summary;
    final requestedSafety =
        OperationSafety.fromString(args['safety']?.toString() ?? 'readOnly');
    final params = (args['parameters'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => ParameterSpec.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    late final CapabilityOperation candidate;
    if (kind == 'http') {
      final method = (args['method']?.toString() ?? 'GET').toUpperCase();
      final routePath = normalizeRoutePath(args['routePath']?.toString() ?? '/');
      candidate = CapabilityOperation(
        id: 'rules_http_$toolName',
        toolName: toolName,
        method: method,
        path: routePath,
        summary: summary,
        description: description,
        safety: requestedSafety,
        enabled: requestedSafety == OperationSafety.readOnly,
        requiresConfirmation: requestedSafety == OperationSafety.destructive,
        source: OperationSource.rules,
        parameters: params,
        sourceFile: '.dev-mcp/rules.yaml',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: method,
          path: routePath,
          parameters: params,
        ),
      );
    } else {
      final executable = args['executable']?.toString().trim() ?? '';
      if (executable.isEmpty) {
        return _error('Missing required parameter "executable" for kind=cli.');
      }
      final baseArgs = (args['args'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      final workingDir = args['workingDirectory']?.toString() ?? '.';
      final cliPath = 'cli://rules/$toolName';
      candidate = CapabilityOperation(
        id: 'rules_cli_$toolName',
        toolName: toolName,
        method: 'CLI',
        path: cliPath,
        summary: summary,
        description: description,
        safety: requestedSafety,
        enabled: requestedSafety == OperationSafety.readOnly,
        requiresConfirmation: requestedSafety == OperationSafety.destructive,
        source: OperationSource.rules,
        parameters: params,
        sourceFile: '.dev-mcp/rules.yaml',
        sourceLine: 1,
        fingerprint: computeOperationFingerprint(
          method: 'CLI',
          path: cliPath,
          parameters: params,
        ),
        metadata: {
          'executable': executable,
          'baseArgs': baseArgs,
          'workingDirectory': workingDir,
        },
      );
    }

    final classified = _safetyClassifier.classify(candidate);
    final rulesFile = _rulesManager.upsertOperation(
      projectPath: targetPath,
      operation: classified,
    );
    final rescanned = _scanner.scan(targetPath);

    GeneratedArtifacts? artifacts;
    if (args['regenerate'] == true) {
      artifacts = _generator.generate(rescanned);
    }

    return _ok({
      'rulesFile': rulesFile.path,
      'registeredOperation': classified.toJson(),
      'totalOperations': rescanned.operations.length,
      if (artifacts != null) 'artifacts': artifacts.toJson(),
    });
  }

  String _resolveTargetPath(String? rawPath) {
    final trimmed = rawPath?.trim() ?? '';
    if (trimmed.isEmpty) return _defaultProjectPath;
    return p.normalize(p.absolute(trimmed));
  }

  Map<String, dynamic> _ok(Map<String, dynamic> payload) => {
        'isError': false,
        'content': [
          {'type': 'text', 'text': const JsonEncoder.withIndent('  ').convert(payload)},
        ],
      };

  Map<String, dynamic> _error(String message) => {
        'isError': true,
        'content': [
          {'type': 'text', 'text': message},
        ],
      };
}
