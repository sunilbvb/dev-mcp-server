import 'dart:convert';

import 'package:dev_mcp_core/models.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_client.dart';
import 'ui_badges.dart';

class InspectorChatTab extends StatefulWidget {
  const InspectorChatTab({
    super.key,
    required this.api,
    required this.report,
    required this.outputDir,
    required this.bridgeRunning,
    required this.onBridgeChanged,
  });

  final DevMcpApiClient api;
  final CapabilityReport report;
  final String outputDir;
  final bool bridgeRunning;
  final ValueChanged<bool> onBridgeChanged;

  @override
  State<InspectorChatTab> createState() => _InspectorChatTabState();
}

class _InspectorChatTabState extends State<InspectorChatTab> {
  final TextEditingController _argsCtrl = TextEditingController(text: '{}');
  final TextEditingController _chatCtrl = TextEditingController();
  final TextEditingController _geminiKeyCtrl = TextEditingController();
  final TextEditingController _baseUrlOverrideCtrl = TextEditingController();

  List<Map<String, dynamic>> _tools = [];
  Map<String, dynamic>? _selectedTool;
  final Map<String, dynamic> _formValues = {};
  String? _inspectorOutput;
  bool _busy = false;
  final List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _activity = [];
  Map<String, dynamic>? _evalResults;

  @override
  void initState() {
    super.initState();
    _baseUrlOverrideCtrl.text = widget.report.baseUrl;
    if (widget.bridgeRunning) {
      _refreshTools();
    }
  }

  @override
  void dispose() {
    _argsCtrl.dispose();
    _chatCtrl.dispose();
    _geminiKeyCtrl.dispose();
    _baseUrlOverrideCtrl.dispose();
    super.dispose();
  }

  void _selectTool(Map<String, dynamic>? tool) {
    _selectedTool = tool;
    _formValues.clear();
    if (tool != null) {
      final schema = tool['inputSchema'] as Map? ?? const {};
      final props = Map<String, dynamic>.from(
        schema['properties'] as Map? ?? const {},
      );
      for (final entry in props.entries) {
        final spec = Map<String, dynamic>.from(entry.value as Map? ?? const {});
        final enumVals = spec['enum'] as List<dynamic>?;
        if (enumVals != null && enumVals.isNotEmpty) {
          _formValues[entry.key] = enumVals.first.toString();
        } else if (spec['type'] == 'boolean') {
          _formValues[entry.key] = false;
        }
      }
    }
    _syncArgsTextFromForm();
  }

  void _syncArgsTextFromForm() {
    final cleaned = <String, dynamic>{};
    _formValues.forEach((key, value) {
      if (value != null && value.toString().isNotEmpty) {
        cleaned[key] = value;
      }
    });
    _argsCtrl.text = const JsonEncoder.withIndent('  ').convert(cleaned);
  }

  Future<void> _startBridge() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.startBridge(
        outputDir: widget.outputDir,
        baseUrlOverride: _baseUrlOverrideCtrl.text.trim(),
      );
      final tools = (res['tools'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      setState(() {
        _tools = tools;
        _selectTool(tools.isNotEmpty ? tools.first : null);
        _inspectorOutput = const JsonEncoder.withIndent('  ').convert(res['initialize']);
      });
      widget.onBridgeChanged(true);
    } catch (e) {
      setState(() => _inspectorOutput = 'Failed to start bridge: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _stopBridge() async {
    await widget.api.stopBridge();
    setState(() {
      _tools = [];
      _selectTool(null);
    });
    widget.onBridgeChanged(false);
  }

  Future<void> _refreshTools() async {
    try {
      final tools = await widget.api.listMcpTools();
      setState(() {
        _tools = tools;
        if (_selectedTool == null && tools.isNotEmpty) {
          _selectTool(tools.first);
        }
      });
    } catch (_) {}
  }

  Future<void> _callSelectedTool() async {
    final tool = _selectedTool;
    if (tool == null) return;
    setState(() => _busy = true);
    try {
      final parsedArgs = _argsCtrl.text.trim().isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(_argsCtrl.text) as Map);
      final outcome = await widget.api.callMcpTool(
        tool['name'] as String,
        parsedArgs,
      );
      setState(() {
        _inspectorOutput = const JsonEncoder.withIndent('  ').convert(outcome);
      });
      await _refreshActivity();
    } catch (e) {
      setState(() => _inspectorOutput = 'Tool call failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _refreshActivity() async {
    try {
      final entries = await widget.api.fetchActivity();
      if (mounted) {
        setState(() => _activity = entries);
      }
    } catch (_) {}
  }

  Future<void> _replayEntry(Map<String, dynamic> entry) async {
    setState(() => _busy = true);
    try {
      final name = entry['toolName']?.toString() ?? '';
      final args = Map<String, dynamic>.from(
        (entry['arguments'] as Map?) ?? const {},
      );
      final outcome = await widget.api.replayCall(
        toolName: name,
        arguments: args,
      );
      setState(() {
        _inspectorOutput = const JsonEncoder.withIndent('  ').convert(outcome);
      });
      await _refreshActivity();
    } catch (e) {
      setState(() => _inspectorOutput = 'Replay failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _runEvals() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.runEvals(
        geminiApiKey: _geminiKeyCtrl.text,
      );
      final resultsMap = Map<String, dynamic>.from(
        (res['results'] as Map?) ?? const {},
      );
      setState(() {
        _evalResults = resultsMap;
        _inspectorOutput = const JsonEncoder.withIndent('  ').convert(resultsMap);
      });
    } catch (e) {
      setState(() => _inspectorOutput = 'Eval failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _sendChat() async {
    final text = _chatCtrl.text.trim();
    if (text.isEmpty) return;
    _chatCtrl.clear();

    final historySnapshot = _messages
        .map((m) => {'role': m['role'], 'text': m['text']})
        .toList();

    setState(() {
      _messages.add({'role': 'user', 'text': text});
      _busy = true;
    });

    try {
      final res = await widget.api.sendChat(
        message: text,
        history: historySnapshot,
        geminiApiKey: _geminiKeyCtrl.text,
      );
      setState(() {
        _messages.add({
          'role': 'assistant',
          'mode': res['mode'],
          'text': res['reply']?.toString() ?? '',
          'traces': res['toolTraces'] ?? const [],
        });
      });
    } catch (e) {
      setState(() {
        _messages.add({
          'role': 'assistant',
          'text': 'Error: $e',
          'traces': const [],
        });
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusPill(
                    label: widget.bridgeRunning
                        ? 'MCP Bridge Running (stdio)'
                        : 'MCP Bridge Stopped',
                    color: widget.bridgeRunning
                        ? const Color(0xFF10B981)
                        : const Color(0xFF94A3B8),
                  ),
                  SizedBox(
                    width: 240,
                    child: TextField(
                      controller: _baseUrlOverrideCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Live API Base URL',
                        isDense: true,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _startBridge,
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      widget.bridgeRunning ? 'Restart Bridge' : 'Start MCP Bridge',
                    ),
                  ),
                  if (widget.bridgeRunning)
                    OutlinedButton.icon(
                      onPressed: _stopBridge,
                      icon: const Icon(Icons.stop_rounded),
                      label: const Text('Stop'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _refreshActivity,
                    icon: const Icon(Icons.history_rounded, size: 18),
                    label: Text('Activity (${_activity.length})'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _runEvals,
                    icon: const Icon(Icons.assessment_outlined, size: 18),
                    label: const Text('Run Evals'),
                  ),
                  SizedBox(
                    width: 260,
                    child: TextField(
                      controller: _geminiKeyCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Optional Gemini API Key (multi-turn chat)',
                        hintText: 'Leave empty for offline matcher',
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Row(
              children: [
                Expanded(child: _buildInspectorPane()),
                const SizedBox(width: 14),
                Expanded(child: _buildChatPane()),
              ],
            ),
          ),
          if (_evalResults != null && _evalResults!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Tool-Selection Eval Comparison (Flat vs. Grouped vs. Lazy)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: _evalResults!.entries.map((entry) {
                        final data = Map<String, dynamic>.from(entry.value as Map);
                        final acc = (data['accuracyPercent'] as num?)?.toDouble() ?? 0.0;
                        final tokens = data['estimatedTokens'] ?? 0;
                        final toolsCount = data['toolCount'] ?? 0;
                        return Container(
                          width: 220,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF090D16),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFF1E293B)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                entry.key.toUpperCase(),
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: Color(0xFF38BDF8)),
                              ),
                              const SizedBox(height: 4),
                              LinearProgressIndicator(
                                value: (acc / 100).clamp(0.0, 1.0),
                                minHeight: 6,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${acc.toStringAsFixed(1)}% accuracy | $toolsCount tools | ~$tokens tok',
                                style: const TextStyle(fontSize: 11.5, color: Color(0xFFCBD5E1)),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_activity.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 125,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Recent Agent Activity (audit.jsonl) & Replay',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: ListView.builder(
                          itemCount: _activity.length,
                          itemBuilder: (context, index) {
                            final entry = _activity[index];
                            final name = entry['toolName']?.toString() ?? '';
                            final ms = entry['durationMs'] ?? 0;
                            final isErr = entry['isError'] == true;
                            return Row(
                              children: [
                                Icon(
                                  isErr ? Icons.error_outline : Icons.check_circle_outline,
                                  size: 14,
                                  color: isErr ? const Color(0xFFEF4444) : const Color(0xFF10B981),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '$name (${ms}ms) ${jsonEncode(entry['arguments'] ?? const {})}',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                                  ),
                                ),
                                TextButton(
                                  onPressed: (_busy || !widget.bridgeRunning)
                                      ? null
                                      : () => _replayEntry(entry),
                                  child: const Text('Replay', style: TextStyle(fontSize: 11.5)),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInspectorPane() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'MCP Tool Inspector (Schema Form + JSON-RPC)',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            if (_tools.isEmpty)
              const Text(
                'Generate the MCP server and click "Start MCP Bridge" to inspect and invoke exposed tools.',
                style: TextStyle(color: Color(0xFF94A3B8)),
              )
            else ...[
              DropdownButtonFormField<String>(
                initialValue: _selectedTool?['name'] as String?,
                decoration: const InputDecoration(
                  labelText: 'Exposed MCP Tool',
                  isDense: true,
                ),
                items: _tools
                    .map(
                      (t) => DropdownMenuItem<String>(
                        value: t['name'] as String,
                        child: Text(t['name'] as String),
                      ),
                    )
                    .toList(),
                onChanged: (name) {
                  setState(() {
                    _selectTool(_tools.firstWhere((t) => t['name'] == name));
                  });
                },
              ),
              const SizedBox(height: 8),
              if (_selectedTool != null)
                Text(
                  _selectedTool!['description']?.toString() ?? '',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                ),
              const SizedBox(height: 10),
              ..._buildSchemaFields(),
              const SizedBox(height: 8),
              TextField(
                controller: _argsCtrl,
                maxLines: 3,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  labelText: 'Arguments JSON (synced with form)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _callSelectedTool,
                  icon: const Icon(Icons.send_rounded, size: 16),
                  label: const Text('Call Tool'),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF090D16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF1E293B)),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _inspectorOutput ?? '// JSON-RPC response trace will appear here.',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: Color(0xFFCBD5E1),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSchemaFields() {
    final tool = _selectedTool;
    if (tool == null) return const [];
    final schema = tool['inputSchema'] as Map? ?? const {};
    final props = Map<String, dynamic>.from(schema['properties'] as Map? ?? const {});
    final required = (schema['required'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toSet();

    if (props.isEmpty) return const [];

    return [
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 170),
        child: SingleChildScrollView(
          child: Column(
            children: props.entries.map((entry) {
              final key = entry.key;
              final spec = Map<String, dynamic>.from(entry.value as Map? ?? const {});
              final type = spec['type']?.toString() ?? 'string';
              final enumVals = (spec['enum'] as List<dynamic>?)
                  ?.map((e) => e.toString())
                  .toList();
              final isReq = required.contains(key);
              final label = '$key${isReq ? ' *' : ''} ($type)';

              if (enumVals != null && enumVals.isNotEmpty) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: DropdownButtonFormField<String>(
                    initialValue: _formValues[key]?.toString() ?? enumVals.first,
                    decoration: InputDecoration(labelText: label, isDense: true),
                    items: enumVals
                        .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                        .toList(),
                    onChanged: (val) => setState(() {
                      _formValues[key] = val;
                      _syncArgsTextFromForm();
                    }),
                  ),
                );
              }

              if (type == 'boolean') {
                return SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(label, style: const TextStyle(fontSize: 13)),
                  value: _formValues[key] == true,
                  onChanged: (val) => setState(() {
                    _formValues[key] = val;
                    _syncArgsTextFromForm();
                  }),
                );
              }

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextFormField(
                  key: ValueKey('${tool['name']}_$key'),
                  initialValue: _formValues[key]?.toString() ?? '',
                  decoration: InputDecoration(
                    labelText: label,
                    helperText: spec['description']?.toString(),
                    isDense: true,
                  ),
                  onChanged: (raw) {
                    dynamic parsed = raw;
                    if (type == 'integer') {
                      parsed = int.tryParse(raw.trim());
                    } else if (type == 'number') {
                      parsed = double.tryParse(raw.trim());
                    }
                    _formValues[key] = parsed;
                    _syncArgsTextFromForm();
                  },
                ),
              );
            }).toList(),
          ),
        ),
      ),
    ];
  }

  Widget _buildChatPane() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Test Chat (Multi-Turn)',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
                if (_messages.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => setState(() => _messages.clear()),
                    icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                    label: const Text('Clear'),
                  ),
              ],
            ),
            const Text(
              'Try: "list notes" or "/call create_note {"title":"Idea","body":"Works"}"',
              style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF090D16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF1E293B)),
                ),
                child: ListView.builder(
                  itemCount: _messages.length,
                  itemBuilder: (context, i) {
                    final msg = _messages[i];
                    final isUser = msg['role'] == 'user';
                    final traces = (msg['traces'] as List<dynamic>? ?? const []);
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: isUser
                            ? const Color(0xFF1E293B)
                            : const Color(0xFF111827),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isUser
                                ? 'You'
                                : 'Assistant (${msg['mode'] ?? 'mcp'})',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                              color: isUser
                                  ? const Color(0xFF38BDF8)
                                  : const Color(0xFF10B981),
                            ),
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            msg['text']?.toString() ?? '',
                            style: const TextStyle(fontSize: 13),
                          ),
                          if (traces.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              children: traces
                                  .map(
                                    (t) => StatusPill(
                                      label: 'Called ${t['tool']}',
                                      color: const Color(0xFFA78BFA),
                                      icon: Icons.terminal_rounded,
                                    ),
                                  )
                                  .toList(),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatCtrl,
                    onSubmitted: (_) => _sendChat(),
                    decoration: const InputDecoration(
                      hintText: 'Ask the project to do something...',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: (_busy || !widget.bridgeRunning) ? null : _sendChat,
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                  label: const Text('Send'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
