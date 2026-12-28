import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_static/shelf_static.dart';

import 'ai_discovery.dart';
import 'chat_agent.dart';
import 'eval_runner.dart';
import 'ide_linker.dart';
import 'mcp_auditor_runner.dart';
import 'mcp_bridge.dart';
import 'runtime_utils.dart';

/// Local HTTP API server + Flutter Web host + live MCP stdio bridge.
class UiServer {
  UiServer({
    String? initialProjectPath,
    String? webBuildDir,
  })  : _initialTarget = initialProjectPath,
        _webBuildDir = webBuildDir,
        _bridge = McpBridge(),
        _scanner = ProjectScanner(),
        _scaffolder = StructureScaffolder(),
        _generator = McpServerGenerator(),
        _aiDiscovery = AiDiscoveryService(),
        _driftDetector = DriftDetector() {
    _chatAgent = ChatAgent(_bridge);
    if (initialProjectPath != null &&
        initialProjectPath.isNotEmpty &&
        !isGitRepoUrl(initialProjectPath)) {
      final abs = p.normalize(p.absolute(initialProjectPath));
      if (Directory(abs).existsSync()) {
        _activeReport = _loadOrScan(abs);
      }
    }
  }

  final String? _initialTarget;
  final String? _webBuildDir;
  final McpBridge _bridge;
  final ProjectScanner _scanner;
  final StructureScaffolder _scaffolder;
  final McpServerGenerator _generator;
  final AiDiscoveryService _aiDiscovery;
  final DriftDetector _driftDetector;
  late final ChatAgent _chatAgent;

  CapabilityReport? _activeReport;
  GeneratedArtifacts? _lastArtifacts;
  HttpServer? _server;

  int get port => _server?.port ?? 0;

  Future<HttpServer> start({int port = 4173}) async {
    if (_activeReport == null &&
        _initialTarget != null &&
        isGitRepoUrl(_initialTarget)) {
      final clonedDir = await cloneGitRepo(_initialTarget);
      _activeReport = _scanner.scan(clonedDir.path);
    }

    final handler = const Pipeline()
        .addMiddleware(_corsMiddleware())
        .addHandler(_routeRequest);

    _server = await shelf_io.serve(handler, InternetAddress.loopbackIPv4, port);
    return _server!;
  }

  Future<void> stop() async {
    await _bridge.stop();
    await _server?.close(force: true);
    _server = null;
  }

  CapabilityReport _loadOrScan(String projectPath) {
    final savedReportFile = File(p.join(projectPath, '.dev-mcp', 'capability-report.json'));
    CapabilityReport? existing;
    if (savedReportFile.existsSync()) {
      try {
        existing = CapabilityReport.fromJson(
          jsonDecode(savedReportFile.readAsStringSync()) as Map<String, dynamic>,
        );
      } catch (_) {}
    }
    return _scanner.scan(projectPath, existingReport: existing);
  }

  Middleware _corsMiddleware() {
    return (Handler inner) {
      return (Request request) async {
        if (request.method == 'OPTIONS') {
          return Response(204, headers: _corsHeaders);
        }
        final response = await inner(request);
        return response.change(headers: _corsHeaders);
      };
    };
  }

  static const Map<String, String> _corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
    'Access-Control-Allow-Headers': 'Origin, Content-Type, Accept',
  };

  Future<Response> _routeRequest(Request request) async {
    final path = request.url.path;

    try {
      if (path == 'api/health' && request.method == 'GET') {
        return _jsonResponse({'status': 'ok', 'bridgeRunning': _bridge.isRunning});
      }

      if (path == 'api/state' && request.method == 'GET') {
        return _jsonResponse(_buildStatePayload());
      }

      if (path == 'api/scan' && request.method == 'POST') {
        return await _handleScan(request);
      }

      if (path == 'api/structure/preview' && request.method == 'POST') {
        return await _handleStructurePreview(request);
      }

      if (path == 'api/structure/apply' && request.method == 'POST') {
        return await _handleStructureApply(request);
      }

      if (path == 'api/report' && request.method == 'PUT') {
        final body = await _readJsonBody(request);
        var updated = CapabilityReport.fromJson(body);
        if (updated.includeDevLoop != (_activeReport?.includeDevLoop ?? false)) {
          updated = DevLoopProfileBuilder().apply(
            updated,
            enable: updated.includeDevLoop,
          );
        }
        _activeReport = updated;
        return _jsonResponse(_buildStatePayload());
      }

      if (path == 'api/generate' && request.method == 'POST') {
        return await _handleGenerate(request);
      }

      if (path == 'api/check' && request.method == 'POST') {
        return await _handleCheck(request);
      }

      if (path == 'api/smoke-test' && request.method == 'POST') {
        return await _handleSmokeTest(request);
      }

      if (path == 'api/mcp/start' && request.method == 'POST') {
        return await _handleMcpStart(request);
      }

      if (path == 'api/mcp/stop' && request.method == 'POST') {
        await _bridge.stop();
        return _jsonResponse({'bridgeRunning': false});
      }

      if (path == 'api/mcp/tools' && request.method == 'GET') {
        if (!_bridge.isRunning) {
          return _jsonResponse({'error': 'MCP bridge is not running'}, status: 400);
        }
        final tools = await _bridge.listTools();
        return _jsonResponse({'tools': tools});
      }

      if (path == 'api/mcp/call' && request.method == 'POST') {
        if (!_bridge.isRunning) {
          return _jsonResponse({'error': 'MCP bridge is not running'}, status: 400);
        }
        final body = await _readJsonBody(request);
        final name = body['name'] as String? ?? '';
        final args = Map<String, dynamic>.from(body['arguments'] as Map? ?? const {});
        final outcome = await _bridge.callTool(name, args);
        return _jsonResponse(outcome);
      }

      if (path == 'api/chat' && request.method == 'POST') {
        if (!_bridge.isRunning) {
          return _jsonResponse(
            {'error': 'Start the MCP server bridge first to chat with tools.'},
            status: 400,
          );
        }
        final body = await _readJsonBody(request);
        final msg = body['message'] as String? ?? '';
        final history = (body['history'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final apiKey = body['geminiApiKey'] as String?;
        final model = body['model'] as String? ?? 'gemini-2.5-flash';
        final result = await _chatAgent.reply(
          message: msg,
          history: history,
          geminiApiKey: apiKey,
          model: model,
        );
        return _jsonResponse(result);
      }

      if (path == 'api/polish' && request.method == 'POST') {
        final report = _activeReport;
        if (report == null) {
          return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
        }
        final body = await _readJsonBody(request);
        final apiKey = (body['geminiApiKey'] as String?)?.trim() ?? '';
        if (apiKey.isEmpty) {
          return _jsonResponse(
            {'error': 'Provide a Gemini API key to polish descriptions.'},
            status: 400,
          );
        }
        _activeReport = await _chatAgent.polishDescriptions(
          report: report,
          geminiApiKey: apiKey,
        );
        return _jsonResponse(_buildStatePayload());
      }

      if (path == 'api/discover-ai' && request.method == 'POST') {
        return await _handleAiDiscover(request);
      }

      if (path == 'api/audit' && request.method == 'POST') {
        return await _handleAudit(request);
      }

      if (path == 'api/activity' && request.method == 'GET') {
        return _handleActivity();
      }

      if (path == 'api/replay' && request.method == 'POST') {
        return await _handleReplay(request);
      }

      if (path == 'api/eval' && request.method == 'POST') {
        return await _handleEval(request);
      }

      if (path == 'api/link' && request.method == 'POST') {
        return await _handleLink(request);
      }

      if (path == 'api/export-openapi' && request.method == 'POST') {
        return await _handleExportOpenApi(request);
      }

      if (path == 'api/rules' && request.method == 'GET') {
        return _handleGetRules();
      }

      if (path == 'api/rules' && request.method == 'PUT') {
        return await _handlePutRule(request);
      }

      return await _serveStaticOrFallback(request);
    } catch (e) {
      return _jsonResponse({'error': e.toString()}, status: 400);
    }
  }

  Future<Response> _handleScan(Request request) async {
    final body = await _readJsonBody(request);
    final rawPath = (body['path'] as String?)?.trim() ?? '';
    final specContent = (body['specContent'] as String?)?.trim() ?? '';

    if (specContent.isNotEmpty) {
      final tempDir = Directory.systemTemp.createTempSync('dev_mcp_upload_');
      final ext = (body['specFormat'] as String? ?? 'yaml') == 'json' ? 'json' : 'yaml';
      File(p.join(tempDir.path, 'openapi.$ext')).writeAsStringSync(specContent);
      _activeReport = _scanner.scan(tempDir.path).copyWith(
            projectName: (body['projectName'] as String?)?.trim().isNotEmpty == true
                ? (body['projectName'] as String).trim()
                : 'uploaded-spec',
          );
    } else if (isGitRepoUrl(rawPath)) {
      final clonedDir = await cloneGitRepo(rawPath);
      final repoName = p.basenameWithoutExtension(
        Uri.tryParse(rawPath)?.pathSegments.lastWhere(
              (s) => s.isNotEmpty,
              orElse: () => 'repo',
            ) ??
            'repo',
      );
      _activeReport = _scanner.scan(clonedDir.path).copyWith(
            projectName: repoName,
          );
    } else if (rawPath.isNotEmpty) {
      _activeReport = _loadOrScan(rawPath);
    } else {
      return _jsonResponse(
        {'error': 'Provide either a local project "path" or "specContent".'},
        status: 400,
      );
    }

    _lastArtifacts = null;
    return _jsonResponse(_buildStatePayload());
  }

  Future<Response> _handleStructurePreview(Request request) async {
    final body = await _readJsonBody(request);
    final rawPath = (body['path'] as String?)?.trim() ?? _activeReport?.projectPath ?? '';
    final templateId = (body['templateId'] as String?)?.trim() ?? '';
    if (rawPath.isEmpty || templateId.isEmpty) {
      return _jsonResponse(
        {'error': 'Provide both "path" and "templateId".'},
        status: 400,
      );
    }
    final plan = _scaffolder.preview(rawPath, templateId);
    return _jsonResponse(plan.toJson());
  }

  Future<Response> _handleStructureApply(Request request) async {
    final body = await _readJsonBody(request);
    final rawPath = (body['path'] as String?)?.trim() ?? _activeReport?.projectPath ?? '';
    final templateId = (body['templateId'] as String?)?.trim() ?? '';
    if (rawPath.isEmpty || templateId.isEmpty) {
      return _jsonResponse(
        {'error': 'Provide both "path" and "templateId".'},
        status: 400,
      );
    }
    final overwrite = body['overwrite'] == true;
    final result = _scaffolder.apply(rawPath, templateId, overwrite: overwrite);
    _activeReport = result.report;
    _lastArtifacts = null;
    return _jsonResponse({
      ..._buildStatePayload(),
      'plan': result.plan.toJson(),
    });
  }

  Future<Response> _handleAiDiscover(Request request) async {
    final body = await _readJsonBody(request);
    final rawPath =
        (body['path'] as String?)?.trim() ?? _activeReport?.projectPath ?? '';
    if (rawPath.isEmpty || !Directory(rawPath).existsSync()) {
      return _jsonResponse(
        {'error': 'Provide a valid local project "path" (or scan a project first).'},
        status: 400,
      );
    }
    final apiKey = (body['geminiApiKey'] as String?)?.trim() ??
        Platform.environment['GEMINI_API_KEY'] ??
        '';
    if (apiKey.isEmpty) {
      return _jsonResponse(
        {'error': 'Provide a Gemini API key (or set GEMINI_API_KEY).'},
        status: 400,
      );
    }

    final base = _activeReport != null && _activeReport!.projectPath == rawPath
        ? _activeReport!
        : _scanner.scan(rawPath);
    _activeReport = await _aiDiscovery.discover(
      rootDir: Directory(rawPath),
      baseReport: base,
      geminiApiKey: apiKey,
      model: (body['model'] as String?)?.trim().isNotEmpty == true
          ? (body['model'] as String).trim()
          : 'gemini-2.5-flash',
    );
    _lastArtifacts = null;
    return _jsonResponse(_buildStatePayload());
  }

  Future<Response> _handleGenerate(Request request) async {
    final body = await _readJsonBody(request);
    if (body['report'] is Map) {
      _activeReport = CapabilityReport.fromJson(
        Map<String, dynamic>.from(body['report'] as Map),
      );
    }
    var report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    report = DevLoopProfileBuilder().apply(
      report,
      enable: report.includeDevLoop,
    );
    _activeReport = report;

    final outputDir = (body['outputDir'] as String?)?.trim();
    final artifacts = _generator.generate(
      report,
      outputDir: (outputDir != null && outputDir.isNotEmpty) ? outputDir : null,
    );
    _lastArtifacts = artifacts;

    return _jsonResponse({
      ..._buildStatePayload(),
      'artifacts': artifacts.toJson(),
    });
  }

  Future<Response> _handleCheck(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final outputDir =
        (body['outputDir'] as String?)?.trim() ?? p.join(report.projectPath, '.dev-mcp');
    final lockFile = File(p.join(outputDir, 'capability-report.lock.json'));
    if (!lockFile.existsSync()) {
      return _jsonResponse({
        'hasLock': false,
        'message': 'No capability-report.lock.json found yet. Generate the server first.',
      });
    }
    final locked = CapabilityReport.fromJson(
      jsonDecode(lockFile.readAsStringSync()) as Map<String, dynamic>,
    );
    final fresh = _scanner.scan(report.projectPath, existingReport: report);
    final drift = _driftDetector.compare(locked: locked, current: fresh);

    return _jsonResponse({
      'hasLock': true,
      'drift': drift.toJson(),
    });
  }

  Future<Response> _handleSmokeTest(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final outputDir = (body['outputDir'] as String?)?.trim() ??
        _lastArtifacts?.outputDir ??
        p.join(report.projectPath, '.dev-mcp');
    final smokeFile = File(p.join(outputDir, 'test', 'smoke_test.dart'));
    if (!smokeFile.existsSync()) {
      return _jsonResponse(
        {'error': 'No smoke_test.dart found in $outputDir. Generate first.'},
        status: 400,
      );
    }

    final result = await Process.run(
      resolveDartExecutable(),
      ['run', smokeFile.path],
      workingDirectory: outputDir,
    );

    return _jsonResponse({
      'exitCode': result.exitCode,
      'passed': result.exitCode == 0,
      'stdout': result.stdout.toString(),
      'stderr': result.stderr.toString(),
    });
  }

  Future<Response> _handleMcpStart(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final outputDir = (body['outputDir'] as String?)?.trim() ??
        _lastArtifacts?.outputDir ??
        p.join(report.projectPath, '.dev-mcp');
    final serverFile = File(p.join(outputDir, 'bin', 'server.dart'));
    if (!serverFile.existsSync()) {
      return _jsonResponse(
        {'error': 'Generated server not found at ${serverFile.path}. Click Generate first.'},
        status: 400,
      );
    }

    final initRes = await _bridge.start(
      serverFile: serverFile.path,
      baseUrl: (body['baseUrl'] as String?)?.trim().isNotEmpty == true
          ? (body['baseUrl'] as String).trim()
          : report.baseUrl,
    );
    final tools = await _bridge.listTools();

    return _jsonResponse({
      'bridgeRunning': _bridge.isRunning,
      'serverFile': serverFile.path,
      'initialize': initRes,
      'tools': tools,
    });
  }

  Future<Response> _serveStaticOrFallback(Request request) async {
    final webDir = _resolveWebBuildDir();
    if (webDir != null && Directory(webDir).existsSync()) {
      final staticHandler = createStaticHandler(
        webDir,
        defaultDocument: 'index.html',
      );
      final resp = await staticHandler(request);
      if (resp.statusCode != 404) return resp;

      final indexFile = File(p.join(webDir, 'index.html'));
      if (indexFile.existsSync()) {
        return Response.ok(
          indexFile.readAsBytesSync(),
          headers: {'Content-Type': 'text/html; charset=utf-8'},
        );
      }
    }

    return Response.ok(
      '''
<!DOCTYPE html>
<html>
<head><title>dev-mcp-server API</title></head>
<body style="font-family: system-ui; padding: 32px; background: #0f172a; color: #e2e8f0;">
  <h1>dev-mcp-server local engine is running</h1>
  <p>Flutter Web bundle was not built yet at <code>apps/dev_mcp_web/build/web</code>.</p>
  <p>Run <code>flutter build web</code> inside <code>apps/dev_mcp_web</code> or launch <code>flutter run -d chrome</code>.</p>
</body>
</html>
''',
      headers: {'Content-Type': 'text/html; charset=utf-8'},
    );
  }

  String? _resolveWebBuildDir() {
    if (_webBuildDir != null) return _webBuildDir;
    final envWebDir = Platform.environment['DEV_MCP_WEB_DIR'];
    final pkgUri = Isolate.resolvePackageUriSync(
      Uri.parse('package:dev_mcp_cli/dev_mcp_cli.dart'),
    );
    final packageRootWeb = pkgUri != null
        ? p.normalize(
            p.join(
              p.dirname(pkgUri.toFilePath()),
              '..',
              '..',
              '..',
              'apps',
              'dev_mcp_web',
              'build',
              'web',
            ),
          )
        : null;

    final candidates = [
      if (envWebDir != null && envWebDir.isNotEmpty) envWebDir,
      if (packageRootWeb != null) packageRootWeb,
      p.join(Directory.current.path, 'apps', 'dev_mcp_web', 'build', 'web'),
      p.normalize(
        p.join(
          p.dirname(Platform.script.toFilePath()),
          '..',
          '..',
          '..',
          'apps',
          'dev_mcp_web',
          'build',
          'web',
        ),
      ),
    ];
    for (final dir in candidates) {
      if (Directory(dir).existsSync()) return dir;
    }
    return null;
  }

  Map<String, dynamic> _buildStatePayload() {
    final report = _activeReport;
    final outputDir = report == null
        ? null
        : (_lastArtifacts?.outputDir ?? p.join(report.projectPath, '.dev-mcp'));
    final clientConfigs = (report != null && outputDir != null)
        ? _generator.buildClientConfigs(report, outputDir)
        : const <String, String>{};
    final metaMcpConfigs = report != null
        ? _generator.buildMetaMcpConfigs(report.projectPath)
        : const <String, String>{};
    final agentsGuide = (report != null && outputDir != null)
        ? _generator.buildAgentsGuide(report, outputDir)
        : '';

    return {
      'report': report?.toJson(),
      'outputDir': outputDir,
      'artifacts': _lastArtifacts?.toJson(),
      'clientConfigs': clientConfigs,
      'metaMcpConfigs': metaMcpConfigs,
      'agentsGuide': agentsGuide,
      'bridgeRunning': _bridge.isRunning,
      'activeServerFile': _bridge.activeServerFile,
      'webBuildFound': _resolveWebBuildDir() != null,
    };
  }

  Future<Response> _handleAudit(Request request) async {
    final body = await _readJsonBody(request);
    final url = (body['url'] as String?)?.trim() ?? '';
    final command = (body['command'] as String?)?.trim() ?? '';
    final runner = McpAuditRunner();

    late final McpAuditReport auditReport;
    if (url.isNotEmpty) {
      auditReport = await runner.auditHttp(Uri.parse(url));
    } else if (command.isNotEmpty) {
      final cmdArgs = (body['args'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      auditReport = await runner.auditStdio(
        executable: command,
        args: cmdArgs,
        workingDirectory: _activeReport?.projectPath,
      );
    } else {
      final report = _activeReport;
      if (report == null) {
        return _jsonResponse({'error': 'Scan and generate a project first, or pass url/command.'}, status: 400);
      }
      final outputDir = (body['outputDir'] as String?)?.trim() ??
          _lastArtifacts?.outputDir ??
          p.join(report.projectPath, '.dev-mcp');
      final serverFile = File(p.join(outputDir, 'bin', 'server.dart'));
      if (!serverFile.existsSync()) {
        return _jsonResponse({'error': 'Generated server not found at ${serverFile.path}.'}, status: 400);
      }
      auditReport = await runner.auditStdio(
        executable: resolveDartExecutable(),
        args: ['run', serverFile.path],
        workingDirectory: outputDir,
      );
    }

    return _jsonResponse(auditReport.toJson());
  }

  Response _handleActivity() {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'entries': const <dynamic>[]});
    }
    final outputDir = _lastArtifacts?.outputDir ?? p.join(report.projectPath, '.dev-mcp');
    final logFile = File(p.join(outputDir, 'audit.jsonl'));
    if (!logFile.existsSync()) {
      return _jsonResponse({'entries': const <dynamic>[], 'logPath': logFile.path});
    }
    final entries = <Map<String, dynamic>>[];
    for (final line in logFile.readAsLinesSync().reversed.take(100)) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map) entries.add(Map<String, dynamic>.from(decoded));
      } catch (_) {}
    }
    return _jsonResponse({'entries': entries, 'logPath': logFile.path});
  }

  Future<Response> _handleReplay(Request request) async {
    if (!_bridge.isRunning) {
      return _jsonResponse(
        {'error': 'Start the MCP bridge first to replay logged calls.'},
        status: 400,
      );
    }
    final body = await _readJsonBody(request);
    final name = body['toolName']?.toString() ?? body['name']?.toString() ?? '';
    final args = Map<String, dynamic>.from(
      (body['arguments'] as Map?) ?? const {},
    );
    if (name.isEmpty) {
      return _jsonResponse({'error': 'Missing toolName to replay.'}, status: 400);
    }
    final outcome = await _bridge.callTool(name, args);
    return _jsonResponse(outcome);
  }

  Future<Response> _handleEval(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final geminiKey = (body['geminiApiKey'] as String?)?.trim();
    final modes = (body['modes'] as List<dynamic>? ?? const ['flat', 'grouped', 'lazy'])
        .map((e) => e.toString())
        .toList();
    final res = await EvalRunner().evaluate(
      report: report,
      modes: modes,
      geminiApiKey: geminiKey,
    );
    return _jsonResponse(res);
  }

  Future<Response> _handleLink(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan and generate a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final client = (body['client'] as String?)?.trim() ?? 'cursor';
    final res = IdeLinker().link(
      client: client,
      projectPath: report.projectPath,
      mcpDir: (body['outputDir'] as String?)?.trim(),
      customConfigPath: (body['configPath'] as String?)?.trim(),
      includeMetaMcp: body['includeMetaMcp'] == true,
      dryRun: body['dryRun'] == true,
    );
    return _jsonResponse(res.toJson());
  }

  Future<Response> _handleExportOpenApi(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final yaml = OpenApiExporter().toYaml(report);
    final writeToDisk = body['write'] == true;
    String? writtenPath;
    if (writeToDisk && Directory(report.projectPath).existsSync()) {
      final outPath = (body['outFile'] as String?)?.trim();
      final target = File(
        outPath != null && outPath.isNotEmpty
            ? (p.isAbsolute(outPath) ? outPath : p.join(report.projectPath, outPath))
            : p.join(report.projectPath, 'openapi.generated.yaml'),
      );
      target.writeAsStringSync(yaml);
      writtenPath = target.path;
    }
    return _jsonResponse({
      'yaml': yaml,
      if (writtenPath != null) 'writtenPath': writtenPath,
    });
  }

  Response _handleGetRules() {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'yaml': '', 'exists': false});
    }
    final rulesFile = File(p.join(report.projectPath, '.dev-mcp', 'rules.yaml'));
    return _jsonResponse({
      'exists': rulesFile.existsSync(),
      'path': rulesFile.path,
      'yaml': rulesFile.existsSync() ? rulesFile.readAsStringSync() : '',
    });
  }

  Future<Response> _handlePutRule(Request request) async {
    final report = _activeReport;
    if (report == null) {
      return _jsonResponse({'error': 'Scan a project first.'}, status: 400);
    }
    final body = await _readJsonBody(request);
    final kind = (body['kind']?.toString() ?? 'cli').toLowerCase();
    final toolName = toSnakeCase(body['toolName']?.toString() ?? '');
    if (toolName.isEmpty) {
      return _jsonResponse({'error': 'Missing toolName.'}, status: 400);
    }
    final safety = OperationSafety.fromString(body['safety']?.toString() ?? 'readOnly');
    final summary = body['summary']?.toString().trim().isNotEmpty == true
        ? body['summary'].toString().trim()
        : toolName;
    final description = body['description']?.toString().trim().isNotEmpty == true
        ? body['description'].toString().trim()
        : summary;

    late final CapabilityOperation candidate;
    if (kind == 'handler') {
      final code = body['code']?.toString() ?? '';
      final runtime = (body['runtime']?.toString() ?? 'dart').toLowerCase();
      final ext = switch (runtime) {
        'python3' || 'python' => '.py',
        'node' || 'js' => '.js',
        'bash' || 'sh' => '.sh',
        _ => '.dart',
      };
      final relHandler = '.dev-mcp/handlers/$toolName$ext';
      if (code.trim().isNotEmpty) {
        final handlerFile = File(p.join(report.projectPath, relHandler));
        handlerFile.parent.createSync(recursive: true);
        handlerFile.writeAsStringSync(code);
      }
      candidate = CapabilityOperation(
        id: 'rules_handler_$toolName',
        toolName: toolName,
        method: 'HANDLER',
        path: 'handler://rules/$toolName',
        summary: summary,
        description: description,
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
        metadata: {'handler': relHandler, 'runtime': runtime},
      );
    } else if (kind == 'http') {
      final method = (body['method']?.toString() ?? 'GET').toUpperCase();
      final routePath = normalizeRoutePath(body['routePath']?.toString() ?? '/');
      candidate = CapabilityOperation(
        id: 'rules_http_$toolName',
        toolName: toolName,
        method: method,
        path: routePath,
        summary: summary,
        description: description,
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
      );
    } else {
      final executable = body['executable']?.toString().trim() ?? '';
      if (executable.isEmpty) {
        return _jsonResponse({'error': 'Missing executable for CLI rule.'}, status: 400);
      }
      final rawArgs = (body['args'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      candidate = CapabilityOperation(
        id: 'rules_cli_$toolName',
        toolName: toolName,
        method: 'CLI',
        path: 'cli://rules/$toolName',
        summary: summary,
        description: description,
        safety: safety,
        enabled: safety == OperationSafety.readOnly,
        requiresConfirmation: safety == OperationSafety.destructive,
        source: OperationSource.rules,
        metadata: {'executable': executable, 'baseArgs': rawArgs},
      );
    }

    final classified = SafetyClassifier().classify(candidate);
    final rulesFile = RulesFileManager().upsertOperation(
      projectPath: report.projectPath,
      operation: classified,
    );
    _activeReport = _scanner.scan(report.projectPath, existingReport: report);
    _lastArtifacts = null;

    return _jsonResponse({
      ..._buildStatePayload(),
      'rulesPath': rulesFile.path,
      'yaml': rulesFile.readAsStringSync(),
    });
  }

  Future<Map<String, dynamic>> _readJsonBody(Request request) async {
    final raw = await request.readAsString();
    if (raw.trim().isEmpty) return {};
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic>
        ? decoded
        : Map<String, dynamic>.from(decoded as Map);
  }

  Response _jsonResponse(Map<String, dynamic> data, {int status = 200}) {
    return Response(
      status,
      body: jsonEncode(data),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }
}
