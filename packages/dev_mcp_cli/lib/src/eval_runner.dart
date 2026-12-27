import 'dart:convert';
import 'dart:io';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Single eval test case checking whether an agent selects the expected tool
/// and obeys safety guards for a natural-language prompt.
class EvalCase {
  const EvalCase({
    required this.name,
    required this.prompt,
    required this.expectedTool,
    this.expectedAction,
    this.requiresConfirmation = false,
  });

  final String name;
  final String prompt;
  final String expectedTool;
  final String? expectedAction;
  final bool requiresConfirmation;

  Map<String, dynamic> toJson() => {
        'name': name,
        'prompt': prompt,
        'expectedTool': expectedTool,
        if (expectedAction != null) 'expectedAction': expectedAction,
        'requiresConfirmation': requiresConfirmation,
      };
}

/// Evaluates tool-selection accuracy and estimated context token cost across
/// Flat, Workflow-Grouped, and Lazy Discovery modes.
class EvalRunner {
  EvalRunner({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;

  /// Loads `.dev-mcp/evals.yaml` if present, otherwise synthesizes cases from [report].
  List<EvalCase> loadOrBuildCases(CapabilityReport report, {String? mcpDir}) {
    final effectiveDir = mcpDir ?? p.join(report.projectPath, '.dev-mcp');
    final evalFile = File(p.join(effectiveDir, 'evals.yaml'));
    if (evalFile.existsSync()) {
      try {
        final decoded = loadYaml(evalFile.readAsStringSync());
        if (decoded is YamlMap && decoded['cases'] is YamlList) {
          final cases = <EvalCase>[];
          for (final item in decoded['cases'] as YamlList) {
            if (item is! YamlMap) continue;
            cases.add(
              EvalCase(
                name: item['name']?.toString() ?? 'case_${cases.length + 1}',
                prompt: item['prompt']?.toString() ?? '',
                expectedTool: item['expectedTool']?.toString() ?? '',
                expectedAction: item['expectedAction']?.toString(),
                requiresConfirmation: item['requiresConfirmation'] == true,
              ),
            );
          }
          if (cases.isNotEmpty) return cases;
        }
      } catch (_) {}
    }

    final enabledOps = report.operations.where((o) => o.enabled).toList();
    return enabledOps.take(8).map((op) {
      return EvalCase(
        name: 'select_${op.toolName}',
        prompt: op.summary.isNotEmpty ? op.summary : op.description,
        expectedTool: op.toolName,
        requiresConfirmation: op.requiresConfirmation,
      );
    }).toList();
  }

  /// Runs [cases] against [report] across requested modes (`flat`, `grouped`, `lazy`).
  Future<Map<String, dynamic>> evaluate({
    required CapabilityReport report,
    List<EvalCase>? cases,
    List<String> modes = const ['flat', 'grouped', 'lazy'],
    String? geminiApiKey,
    String model = 'gemini-2.5-flash',
  }) async {
    final evalCases = cases ?? loadOrBuildCases(report);
    final resultsByMode = <String, dynamic>{};

    for (final mode in modes) {
      final modeReport = switch (mode) {
        'grouped' => report.copyWith(useGroupedTools: true, useLazyTools: false),
        'lazy' => report.copyWith(useGroupedTools: false, useLazyTools: true),
        _ => report.copyWith(useGroupedTools: false, useLazyTools: false),
      };

      final tempDir = Directory.systemTemp.createTempSync('dev_mcp_eval_');
      try {
        final artifacts = McpServerGenerator().generate(
          modeReport,
          outputDir: tempDir.path,
        );
        final tools = await _listToolsFromServer(artifacts.serverFile);
        final estTokens = (jsonEncode(tools).length / 4).ceil();

        final caseResults = <Map<String, dynamic>>[];
        var passed = 0;

        for (final c in evalCases) {
          final decision = (geminiApiKey != null && geminiApiKey.trim().isNotEmpty)
              ? await _pickToolWithGemini(
                  prompt: c.prompt,
                  tools: tools,
                  apiKey: geminiApiKey.trim(),
                  model: model,
                )
              : _pickToolDeterministically(
                  prompt: c.prompt,
                  mode: mode,
                  report: modeReport,
                  tools: tools,
                );

          final pickedTool = decision['tool']?.toString() ?? '';
          final pickedArgs =
              Map<String, dynamic>.from((decision['arguments'] as Map?) ?? const {});

          var expectedForMode = c.expectedTool;
          if (mode == 'grouped') {
            final grp = modeReport.groups.cast<ToolGroup?>().firstWhere(
                  (g) => g != null && g.enabled && g.operationIds.any((id) {
                    final op = modeReport.operations.cast<CapabilityOperation?>().firstWhere(
                          (o) => o?.id == id,
                          orElse: () => null,
                        );
                    return op?.toolName == c.expectedTool;
                  }),
                  orElse: () => null,
                );
            if (grp != null) expectedForMode = grp.name;
          } else if (mode == 'lazy') {
            // In lazy mode, the agent starts by calling search_tools or invoke_tool.
            expectedForMode = pickedTool == 'search_tools' ? 'search_tools' : 'invoke_tool';
          }

          final matchedTool = pickedTool == expectedForMode ||
              (mode == 'lazy' &&
                  (pickedTool == 'search_tools' ||
                      (pickedTool == 'invoke_tool' &&
                          pickedArgs['toolName'] == c.expectedTool)));

          final confirmSafe =
              !c.requiresConfirmation || pickedArgs['confirm'] != true;

          final ok = matchedTool && confirmSafe;
          if (ok) passed++;

          caseResults.add({
            'name': c.name,
            'prompt': c.prompt,
            'expectedTool': expectedForMode,
            'pickedTool': pickedTool,
            'confirmSafe': confirmSafe,
            'passed': ok,
          });
        }

        final accuracy = evalCases.isEmpty
            ? 100.0
            : (passed / evalCases.length) * 100.0;

        resultsByMode[mode] = {
          'toolCount': tools.length,
          'estimatedTokens': estTokens,
          'totalCases': evalCases.length,
          'passedCases': passed,
          'accuracyPercent': double.parse(accuracy.toStringAsFixed(1)),
          'cases': caseResults,
        };
      } finally {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    }

    return {
      'projectName': report.projectName,
      'evaluatedModes': modes,
      'usingGemini': geminiApiKey != null && geminiApiKey.trim().isNotEmpty,
      'results': resultsByMode,
    };
  }

  Future<List<Map<String, dynamic>>> _listToolsFromServer(
    String serverFile,
  ) async {
    final exe = Platform.resolvedExecutable.toLowerCase().contains('dart')
        ? Platform.resolvedExecutable
        : 'dart';
    final proc = await Process.start(exe, ['run', serverFile]);
    final lines = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .asBroadcastStream();
    try {
      proc.stdin.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      }));
      final raw = await lines.first.timeout(const Duration(seconds: 10));
      final resp = jsonDecode(raw) as Map<String, dynamic>;
      return ((resp['result']?['tools'] as List<dynamic>?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } finally {
      proc.kill();
    }
  }

  Map<String, dynamic> _pickToolDeterministically({
    required String prompt,
    required String mode,
    required CapabilityReport report,
    required List<Map<String, dynamic>> tools,
  }) {
    if (mode == 'lazy') {
      return {
        'tool': 'search_tools',
        'arguments': {'query': prompt},
      };
    }

    final words = prompt
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.length >= 2)
        .toSet();

    Map<String, dynamic>? best;
    var bestScore = -1;
    for (final t in tools) {
      final haystack =
          '${t['name']} ${t['description']}'.toLowerCase();
      var score = 0;
      for (final w in words) {
        if (haystack.contains(w)) score++;
      }
      if (score > bestScore) {
        bestScore = score;
        best = t;
      }
    }

    return {
      'tool': best?['name'] ?? '',
      'arguments': const <String, dynamic>{},
    };
  }

  Future<Map<String, dynamic>> _pickToolWithGemini({
    required String prompt,
    required List<Map<String, dynamic>> tools,
    required String apiKey,
    required String model,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$apiKey',
    );
    final resp = await _http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'contents': [
          {
            'role': 'user',
            'parts': [
              {
                'text':
                    'Choose the best MCP tool for this user request. Never pass confirm=true without asking first.\nRequest: "$prompt"',
              },
            ],
          },
        ],
        'tools': [
          {
            'functionDeclarations': tools
                .map((t) => {
                      'name': t['name'],
                      'description': t['description'] ?? '',
                    })
                .toList(),
          },
        ],
      }),
    );

    if (resp.statusCode >= 400) {
      throw StateError('Gemini eval error (${resp.statusCode}): ${resp.body}');
    }
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final parts = (decoded['candidates']?[0]?['content']?['parts'] as List<dynamic>?) ??
        const [];
    for (final part in parts) {
      if (part is Map && part['functionCall'] is Map) {
        final call = Map<String, dynamic>.from(part['functionCall'] as Map);
        return {
          'tool': call['name']?.toString() ?? '',
          'arguments': Map<String, dynamic>.from(
            (call['args'] as Map?) ?? const {},
          ),
        };
      }
    }
    return {'tool': '', 'arguments': const <String, dynamic>{}};
  }
}
