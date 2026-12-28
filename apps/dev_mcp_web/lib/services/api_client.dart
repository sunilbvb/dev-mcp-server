import 'dart:convert';

import 'package:dev_mcp_core/models.dart';
import 'package:http/http.dart' as http;

/// Snapshot returned by the local `dev-mcp ui` server.
class StudioState {
  const StudioState({
    required this.report,
    required this.outputDir,
    required this.clientConfigs,
    required this.bridgeRunning,
    this.metaMcpConfigs = const {},
    this.agentsGuide = '',
    this.activeServerFile,
  });

  final CapabilityReport? report;
  final String? outputDir;
  final Map<String, String> clientConfigs;
  final Map<String, String> metaMcpConfigs;
  final String agentsGuide;
  final bool bridgeRunning;
  final String? activeServerFile;

  factory StudioState.fromJson(Map<String, dynamic> json) {
    final rawReport = json['report'];
    final rawConfigs = json['clientConfigs'] as Map? ?? const {};
    final rawMetaConfigs = json['metaMcpConfigs'] as Map? ?? const {};
    return StudioState(
      report: rawReport is Map
          ? CapabilityReport.fromJson(Map<String, dynamic>.from(rawReport))
          : null,
      outputDir: json['outputDir'] as String?,
      clientConfigs: rawConfigs.map(
        (k, v) => MapEntry(k.toString(), v.toString()),
      ),
      metaMcpConfigs: rawMetaConfigs.map(
        (k, v) => MapEntry(k.toString(), v.toString()),
      ),
      agentsGuide: json['agentsGuide'] as String? ?? '',
      bridgeRunning: json['bridgeRunning'] as bool? ?? false,
      activeServerFile: json['activeServerFile'] as String?,
    );
  }
}

/// HTTP client communicating with the local `dev-mcp ui` backend.
class DevMcpApiClient {
  DevMcpApiClient({String? baseUrl})
      : baseUrl = baseUrl ?? _resolveDefaultBaseUrl();

  String baseUrl;

  static String _resolveDefaultBaseUrl() {
    if (Uri.base.isScheme('http') || Uri.base.isScheme('https')) {
      final origin = Uri.base.origin;
      // When developing with `flutter run -d chrome`, port differs from 4173.
      if (Uri.base.port != 4173 && Uri.base.host == 'localhost') {
        return 'http://127.0.0.1:4173';
      }
      return origin;
    }
    return 'http://127.0.0.1:4173';
  }

  Future<StudioState> fetchState() async {
    final res = await http.get(Uri.parse('$baseUrl/api/state'));
    return _decodeState(res);
  }

  Future<StudioState> scanPath(String path) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/scan'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': path}),
    );
    return _decodeState(res);
  }

  Future<StudioState> scanOpenApiSpec({
    required String projectName,
    required String specContent,
    required String specFormat,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/scan'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'projectName': projectName,
        'specContent': specContent,
        'specFormat': specFormat,
      }),
    );
    return _decodeState(res);
  }

  Future<StudioState> saveReport(CapabilityReport report) async {
    final res = await http.put(
      Uri.parse('$baseUrl/api/report'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(report.toJson()),
    );
    return _decodeState(res);
  }

  Future<StudioState> generate(
    CapabilityReport report, {
    String? outputDir,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/generate'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'report': report.toJson(),
        if (outputDir != null && outputDir.trim().isNotEmpty)
          'outputDir': outputDir.trim(),
      }),
    );
    return _decodeState(res);
  }

  Future<Map<String, dynamic>> checkDrift({String? outputDir}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/check'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        if (outputDir != null && outputDir.isNotEmpty) 'outputDir': outputDir,
      }),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> runSmokeTest({String? outputDir}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/smoke-test'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        if (outputDir != null && outputDir.isNotEmpty) 'outputDir': outputDir,
      }),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> auditServer({
    String? outputDir,
    String? url,
    String? command,
    List<String> args = const [],
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/audit'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        if (outputDir != null && outputDir.isNotEmpty) 'outputDir': outputDir,
        if (url != null && url.isNotEmpty) 'url': url,
        if (command != null && command.isNotEmpty) 'command': command,
        if (args.isNotEmpty) 'args': args,
      }),
    );
    return _decodeJson(res);
  }

  Future<List<Map<String, dynamic>>> fetchActivity() async {
    final res = await http.get(Uri.parse('$baseUrl/api/activity'));
    final data = _decodeJson(res);
    return (data['entries'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<Map<String, dynamic>> replayCall({
    required String toolName,
    required Map<String, dynamic> arguments,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/replay'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'toolName': toolName, 'arguments': arguments}),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> runEvals({
    List<String> modes = const ['flat', 'grouped', 'lazy'],
    String? geminiApiKey,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/eval'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'modes': modes,
        if (geminiApiKey != null && geminiApiKey.trim().isNotEmpty)
          'geminiApiKey': geminiApiKey.trim(),
      }),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> linkIde({
    required String client,
    String? outputDir,
    bool includeMetaMcp = true,
    bool dryRun = false,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/link'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'client': client,
        if (outputDir != null && outputDir.isNotEmpty) 'outputDir': outputDir,
        'includeMetaMcp': includeMetaMcp,
        'dryRun': dryRun,
      }),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> exportOpenApi({bool write = true}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/export-openapi'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'write': write}),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> fetchRules() async {
    final res = await http.get(Uri.parse('$baseUrl/api/rules'));
    return _decodeJson(res);
  }

  Future<StudioState> saveRule(Map<String, dynamic> payload) async {
    final res = await http.put(
      Uri.parse('$baseUrl/api/rules'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
    return _decodeState(res);
  }

  Future<Map<String, dynamic>> startBridge({
    String? outputDir,
    String? baseUrlOverride,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/mcp/start'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        if (outputDir != null && outputDir.isNotEmpty) 'outputDir': outputDir,
        if (baseUrlOverride != null && baseUrlOverride.isNotEmpty)
          'baseUrl': baseUrlOverride,
      }),
    );
    return _decodeJson(res);
  }

  Future<void> stopBridge() async {
    final res = await http.post(Uri.parse('$baseUrl/api/mcp/stop'));
    _decodeJson(res);
  }

  Future<List<Map<String, dynamic>>> listMcpTools() async {
    final res = await http.get(Uri.parse('$baseUrl/api/mcp/tools'));
    final data = _decodeJson(res);
    return (data['tools'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<Map<String, dynamic>> callMcpTool(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/mcp/call'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name, 'arguments': arguments}),
    );
    return _decodeJson(res);
  }

  Future<Map<String, dynamic>> sendChat({
    required String message,
    List<Map<String, dynamic>> history = const [],
    String? geminiApiKey,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/chat'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'message': message,
        'history': history,
        if (geminiApiKey != null && geminiApiKey.trim().isNotEmpty)
          'geminiApiKey': geminiApiKey.trim(),
      }),
    );
    return _decodeJson(res);
  }

  Future<StudioState> polishDescriptions(String geminiApiKey) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/polish'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'geminiApiKey': geminiApiKey.trim()}),
    );
    return _decodeState(res);
  }

  Future<Map<String, dynamic>> previewStructure({
    required String path,
    required String templateId,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/structure/preview'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': path, 'templateId': templateId}),
    );
    return _decodeJson(res);
  }

  Future<StudioState> applyStructure({
    required String path,
    required String templateId,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/structure/apply'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'path': path, 'templateId': templateId}),
    );
    return _decodeState(res);
  }

  Future<StudioState> discoverWithAi({
    String? path,
    String? geminiApiKey,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/api/discover-ai'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
        if (geminiApiKey != null && geminiApiKey.trim().isNotEmpty)
          'geminiApiKey': geminiApiKey.trim(),
      }),
    );
    return _decodeState(res);
  }

  StudioState _decodeState(http.Response res) =>
      StudioState.fromJson(_decodeJson(res));

  Map<String, dynamic> _decodeJson(http.Response res) {
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode >= 400) {
      throw Exception(decoded['error']?.toString() ?? 'Request failed (${res.statusCode})');
    }
    return decoded;
  }
}
