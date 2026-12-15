import 'dart:convert';

import 'package:dev_mcp_core/dev_mcp_core.dart';
import 'package:http/http.dart' as http;

import 'mcp_bridge.dart';

/// Executes multi-turn test chat prompts against [McpBridge] and optionally polishes descriptions via Gemini.
class ChatAgent {
  ChatAgent(this._bridge);

  final McpBridge _bridge;

  Future<Map<String, dynamic>> reply({
    required String message,
    List<Map<String, dynamic>> history = const [],
    String? geminiApiKey,
    String model = 'gemini-2.5-flash',
  }) async {
    final tools = await _bridge.listTools();
    final apiKey = geminiApiKey?.trim() ?? '';

    if (apiKey.isNotEmpty) {
      return _replyWithGemini(
        message: message,
        history: history,
        tools: tools,
        apiKey: apiKey,
        model: model,
      );
    }

    return _replyDeterministically(message: message, tools: tools);
  }

  /// Uses Gemini to rewrite raw operation & workflow group descriptions into clear LLM-ready copy.
  Future<CapabilityReport> polishDescriptions({
    required CapabilityReport report,
    required String geminiApiKey,
    String model = 'gemini-2.5-flash',
  }) async {
    final promptPayload = {
      'projectName': report.projectName,
      'operations': report.operations
          .map((o) => {
                'id': o.id,
                'method': o.method,
                'path': o.path,
                'summary': o.summary,
              })
          .toList(),
      'groups': report.groups
          .map((g) => {'id': g.id, 'name': g.name, 'description': g.description})
          .toList(),
    };

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=${geminiApiKey.trim()}',
    );
    final resp = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'generationConfig': {'responseMimeType': 'application/json'},
        'contents': [
          {
            'role': 'user',
            'parts': [
              {
                'text':
                    'Rewrite concise, clear, action-oriented MCP tool descriptions for an AI agent. Return JSON with keys "operations" (map of id -> description) and "groups" (map of id -> description).\n\n${jsonEncode(promptPayload)}',
              },
            ],
          },
        ],
      }),
    );

    if (resp.statusCode >= 400) {
      throw StateError('Gemini API error (${resp.statusCode}): ${resp.body}');
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final text = decoded['candidates']?[0]?['content']?['parts']?[0]?['text']
            ?.toString() ??
        '{}';
    final polished = jsonDecode(text) as Map<String, dynamic>;
    final opDescriptions =
        Map<String, dynamic>.from(polished['operations'] as Map? ?? const {});
    final groupDescriptions =
        Map<String, dynamic>.from(polished['groups'] as Map? ?? const {});

    return report.copyWith(
      operations: report.operations.map((op) {
        final desc = opDescriptions[op.id]?.toString().trim();
        return (desc != null && desc.isNotEmpty)
            ? op.copyWith(description: desc)
            : op;
      }).toList(),
      groups: report.groups.map((g) {
        final desc = groupDescriptions[g.id]?.toString().trim();
        return (desc != null && desc.isNotEmpty)
            ? g.copyWith(description: desc)
            : g;
      }).toList(),
    );
  }

  Future<Map<String, dynamic>> _replyWithGemini({
    required String message,
    required List<Map<String, dynamic>> history,
    required List<Map<String, dynamic>> tools,
    required String apiKey,
    required String model,
  }) async {
    final functionDeclarations = tools.map((tool) {
      return {
        'name': tool['name'],
        'description': tool['description'] ?? '',
        'parameters': _sanitizeSchemaForGemini(
          Map<String, dynamic>.from(tool['inputSchema'] as Map? ?? const {}),
        ),
      };
    }).toList();

    final contents = <Map<String, dynamic>>[
      for (final turn in history)
        if ((turn['text']?.toString().trim() ?? '').isNotEmpty)
          {
            'role': turn['role'] == 'assistant' ? 'model' : 'user',
            'parts': [
              {'text': turn['text'].toString()},
            ],
          },
      {
        'role': 'user',
        'parts': [
          {'text': message},
        ],
      },
    ];

    final toolTraces = <Map<String, dynamic>>[];
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$apiKey',
    );

    for (var turn = 0; turn < 6; turn++) {
      final resp = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'contents': contents,
          if (functionDeclarations.isNotEmpty)
            'tools': [
              {'functionDeclarations': functionDeclarations},
            ],
        }),
      );

      if (resp.statusCode >= 400) {
        return {
          'mode': 'gemini',
          'reply': 'Gemini API error (${resp.statusCode}): ${resp.body}',
          'toolTraces': toolTraces,
        };
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final candidates = data['candidates'] as List<dynamic>? ?? const [];
      if (candidates.isEmpty) {
        return {
          'mode': 'gemini',
          'reply': 'No candidate response returned by Gemini.',
          'toolTraces': toolTraces,
        };
      }

      final content = Map<String, dynamic>.from(
        candidates.first['content'] as Map? ?? const {},
      );
      contents.add(content);
      final parts = content['parts'] as List<dynamic>? ?? const [];

      final functionCalls = parts
          .whereType<Map>()
          .where((p) => p.containsKey('functionCall'))
          .map((p) => Map<String, dynamic>.from(p['functionCall'] as Map))
          .toList();

      if (functionCalls.isEmpty) {
        final text = parts
            .whereType<Map>()
            .map((p) => p['text']?.toString() ?? '')
            .join('\n')
            .trim();
        return {
          'mode': 'gemini',
          'reply': text.isEmpty ? '(Empty response)' : text,
          'toolTraces': toolTraces,
        };
      }

      final responseParts = <Map<String, dynamic>>[];
      for (final fc in functionCalls) {
        final name = fc['name'] as String;
        final args = Map<String, dynamic>.from(fc['args'] as Map? ?? const {});
        final callOutcome = await _bridge.callTool(name, args);
        toolTraces.add({
          'tool': name,
          'arguments': args,
          'result': callOutcome['response'],
        });

        responseParts.add({
          'functionResponse': {
            'name': name,
            'response': {
              'result': callOutcome['response']?['result'],
            },
          },
        });
      }

      contents.add({'role': 'user', 'parts': responseParts});
    }

    return {
      'mode': 'gemini',
      'reply': 'Reached max tool-calling turns.',
      'toolTraces': toolTraces,
    };
  }

  Future<Map<String, dynamic>> _replyDeterministically({
    required String message,
    required List<Map<String, dynamic>> tools,
  }) async {
    final trimmed = message.trim();
    if (tools.isEmpty) {
      return {
        'mode': 'offline',
        'reply': 'No MCP tools are currently enabled on the server.',
        'toolTraces': const [],
      };
    }

    if (trimmed.startsWith('/call ')) {
      final rest = trimmed.substring(6).trim();
      final spaceIdx = rest.indexOf(' ');
      final toolName = spaceIdx == -1 ? rest : rest.substring(0, spaceIdx);
      final rawArgs = spaceIdx == -1 ? '{}' : rest.substring(spaceIdx + 1).trim();
      final args = rawArgs.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(rawArgs) as Map);
      final outcome = await _bridge.callTool(toolName, args);
      return {
        'mode': 'offline',
        'reply': _formatToolOutput(toolName, outcome['response']),
        'toolTraces': [
          {'tool': toolName, 'arguments': args, 'result': outcome['response']},
        ],
      };
    }

    final words = trimmed
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.isNotEmpty)
        .toSet();

    Map<String, dynamic>? bestTool;
    var bestScore = 0;

    for (final tool in tools) {
      final name = (tool['name'] as String? ?? '').toLowerCase();
      final desc = (tool['description'] as String? ?? '').toLowerCase();
      var score = 0;
      for (final w in words) {
        if (name.contains(w)) score += 3;
        if (desc.contains(w)) score += 1;
      }
      if (score > bestScore) {
        bestScore = score;
        bestTool = tool;
      }
    }

    bestTool ??= tools.first;
    final toolName = bestTool['name'] as String;
    final args = _inferArgsFromMessage(trimmed, bestTool);
    final outcome = await _bridge.callTool(toolName, args);

    return {
      'mode': 'offline',
      'reply':
          'Matched local tool `$toolName` (no Gemini API key set — offline mode).\n\n${_formatToolOutput(toolName, outcome['response'])}',
      'toolTraces': [
        {'tool': toolName, 'arguments': args, 'result': outcome['response']},
      ],
    };
  }

  Map<String, dynamic> _inferArgsFromMessage(
    String message,
    Map<String, dynamic> tool,
  ) {
    final schema = tool['inputSchema'] as Map? ?? const {};
    final props = schema['properties'] as Map? ?? const {};
    final args = <String, dynamic>{};

    for (final m in RegExp(r'''([A-Za-z_][A-Za-z0-9_]*)\s*[:=]\s*(?:"([^"]*)"|'([^']*)'|(\S+))''')
        .allMatches(message)) {
      final key = m.group(1)!;
      final val = m.group(2) ?? m.group(3) ?? m.group(4) ?? '';
      if (props.containsKey(key)) {
        args[key] = val == 'true' ? true : (val == 'false' ? false : val);
      }
    }

    if (props.containsKey('id') && !args.containsKey('id')) {
      final idMatch = RegExp(r'(?:#|\bid\s+)([A-Za-z0-9_-]+)').firstMatch(message);
      if (idMatch != null) args['id'] = idMatch.group(1);
    }

    return args;
  }

  String _formatToolOutput(String toolName, dynamic rpcResponse) {
    if (rpcResponse is Map) {
      final content = rpcResponse['result']?['content'] as List<dynamic>?;
      if (content != null && content.isNotEmpty) {
        return content.map((c) => c['text']?.toString() ?? '').join('\n');
      }
    }
    return jsonEncode(rpcResponse);
  }

  Map<String, dynamic> _sanitizeSchemaForGemini(Map<String, dynamic> schema) {
    final copy = Map<String, dynamic>.from(schema);
    if ((copy['properties'] as Map?)?.isEmpty ?? true) {
      copy.remove('required');
    }
    return copy;
  }
}
