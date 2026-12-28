import 'package:dev_mcp_core/models.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_client.dart';
import 'ui_badges.dart';

class GenerateExportTab extends StatefulWidget {
  const GenerateExportTab({
    super.key,
    required this.api,
    required this.report,
    required this.outputDir,
    required this.clientConfigs,
    this.metaMcpConfigs = const {},
    this.agentsGuide = '',
    required this.onReportChanged,
    required this.onStateUpdated,
  });

  final DevMcpApiClient api;
  final CapabilityReport report;
  final String outputDir;
  final Map<String, String> clientConfigs;
  final Map<String, String> metaMcpConfigs;
  final String agentsGuide;
  final ValueChanged<CapabilityReport> onReportChanged;
  final ValueChanged<StudioState> onStateUpdated;

  @override
  State<GenerateExportTab> createState() => _GenerateExportTabState();
}

class _GenerateExportTabState extends State<GenerateExportTab> {
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _outputDirCtrl;
  late final TextEditingController _authHeaderCtrl;
  late final TextEditingController _authEnvCtrl;

  bool _busy = false;
  String? _statusLog;
  bool _statusOk = true;
  Map<String, dynamic>? _driftDetails;
  String? _exportedOpenApi;

  @override
  void initState() {
    super.initState();
    _baseUrlCtrl = TextEditingController(text: widget.report.baseUrl);
    _outputDirCtrl = TextEditingController(text: widget.outputDir);
    _authHeaderCtrl = TextEditingController(text: widget.report.authHeaderName);
    _authEnvCtrl = TextEditingController(text: widget.report.authEnvVar);
  }

  @override
  void didUpdateWidget(covariant GenerateExportTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.report.projectPath != widget.report.projectPath) {
      _baseUrlCtrl.text = widget.report.baseUrl;
      _outputDirCtrl.text = widget.outputDir;
      _authHeaderCtrl.text = widget.report.authHeaderName;
      _authEnvCtrl.text = widget.report.authEnvVar;
    }
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _outputDirCtrl.dispose();
    _authHeaderCtrl.dispose();
    _authEnvCtrl.dispose();
    super.dispose();
  }

  CapabilityReport _buildUpdatedReport() {
    return widget.report.copyWith(
      baseUrl: _baseUrlCtrl.text.trim(),
      authHeaderName: _authHeaderCtrl.text.trim(),
      authEnvVar: _authEnvCtrl.text.trim(),
    );
  }

  Future<void> _generate() async {
    setState(() => _busy = true);
    try {
      final updated = _buildUpdatedReport();
      widget.onReportChanged(updated);
      final state = await widget.api.generate(
        updated,
        outputDir: _outputDirCtrl.text,
      );
      widget.onStateUpdated(state);
      setState(() {
        _statusOk = true;
        _statusLog =
            'Generated MCP server, smoke test, lockfile, and client configs in:\n${state.outputDir}';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusLog = 'Generate failed: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _runSmokeTest() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.runSmokeTest(outputDir: _outputDirCtrl.text);
      final passed = res['passed'] == true;
      setState(() {
        _statusOk = passed;
        _statusLog =
            'Smoke test ${passed ? "PASSED" : "FAILED"} (exit ${res['exitCode']}):\n${res['stdout']}\n${res['stderr']}';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusLog = 'Smoke test error: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _checkDrift() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.checkDrift(outputDir: _outputDirCtrl.text);
      if (res['hasLock'] != true) {
        setState(() {
          _statusOk = false;
          _driftDetails = null;
          _statusLog = res['message']?.toString() ?? 'No lockfile yet.';
        });
      } else {
        final drift = Map<String, dynamic>.from(res['drift'] as Map);
        final hasDrift = drift['hasDrift'] == true;
        setState(() {
          _statusOk = !hasDrift;
          _driftDetails = hasDrift ? drift : null;
          _statusLog = hasDrift
              ? 'DRIFT DETECTED — see visual diff below.'
              : 'No drift detected. Codebase matches generated capability-report.lock.json.';
        });
      }
    } catch (e) {
      setState(() {
        _statusOk = false;
        _driftDetails = null;
        _statusLog = 'Drift check failed: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _linkIde(String client) async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.linkIde(
        client: client,
        outputDir: _outputDirCtrl.text,
        includeMetaMcp: true,
      );
      setState(() {
        _statusOk = true;
        _statusLog =
            'Linked "${res['serverKey']}" + dev-mcp-control-plane into ${res['client']}:\n${res['configPath']}'
            '${res['backupPath'] != null ? '\nBackup: ${res['backupPath']}' : ''}';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusLog = 'Link $client failed: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _exportOpenApi() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.exportOpenApi(write: true);
      setState(() {
        _statusOk = true;
        _exportedOpenApi = res['yaml']?.toString();
        _statusLog = res['writtenPath'] != null
            ? 'Exported OpenAPI 3.0.3 spec -> ${res['writtenPath']}'
            : 'Generated OpenAPI 3.0.3 YAML preview below.';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusLog = 'OpenAPI export failed: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _auditServer() async {
    setState(() => _busy = true);
    try {
      final res = await widget.api.auditServer(outputDir: _outputDirCtrl.text);
      final passed = res['passed'] == true;
      final score = res['score'] ?? 0;
      final tools = res['toolCount'] ?? 0;
      final tokens = res['estimatedTokens'] ?? 0;
      final findings = (res['findings'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((f) => '[${f['severity']}] ${f['code']}: ${f['message']}')
          .join('\n');
      setState(() {
        _statusOk = passed;
        _statusLog =
            'MCP Audit ${passed ? "PASSED" : "FAILED"} — Score: $score/100 ($tools tools, ~$tokens tokens)\n'
            '${findings.isEmpty ? "No security or annotation findings." : findings}';
      });
    } catch (e) {
      setState(() {
        _statusOk = false;
        _statusLog = 'Audit failed: $e';
      });
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final configs = widget.clientConfigs;
    const ciSnippet = '''name: MCP Drift Check
on: [pull_request]
jobs:
  check-mcp-drift:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: dart-lang/setup-dart@v1
      - run: dart run packages/dev_mcp_cli/bin/dev_mcp.dart check .''';

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Server Generation Settings',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _baseUrlCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Target API Base URL',
                          hintText: 'http://localhost:3000',
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: TextField(
                        controller: _outputDirCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Output Directory',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _authHeaderCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Optional Auth Header Name',
                          hintText: 'Authorization or X-API-Key',
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: TextField(
                        controller: _authEnvCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Env Var Name for Secret (never stored)',
                          hintText: 'API_TOKEN',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _generate,
                      icon: const Icon(Icons.build_circle_outlined),
                      label: const Text('Generate MCP Server'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _runSmokeTest,
                      icon: const Icon(Icons.science_outlined),
                      label: const Text('Run Smoke Test'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _checkDrift,
                      icon: const Icon(Icons.compare_arrows_rounded),
                      label: const Text('Check Drift'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _auditServer,
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('Audit MCP'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _exportOpenApi,
                      icon: const Icon(Icons.description_outlined),
                      label: const Text('Export OpenAPI'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'One-Click Link IDE:',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFF94A3B8)),
                    ),
                    for (final client in const ['cursor', 'vscode', 'claude', 'antigravity'])
                      ActionChip(
                        avatar: const Icon(Icons.link_rounded, size: 15),
                        label: Text('Link ${client[0].toUpperCase()}${client.substring(1)}'),
                        onPressed: _busy ? null : () => _linkIde(client),
                      ),
                  ],
                ),
                if (_statusLog != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (_statusOk
                              ? const Color(0xFF10B981)
                              : const Color(0xFFEF4444))
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _statusOk
                            ? const Color(0xFF10B981)
                            : const Color(0xFFEF4444),
                      ),
                    ),
                    child: SelectableText(
                      _statusLog!,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
                if (_driftDetails != null) ...[
                  const SizedBox(height: 12),
                  _buildDriftDiffCard(_driftDetails!),
                ],
                if (_exportedOpenApi != null) ...[
                  const SizedBox(height: 12),
                  CopyableCodeCard(
                    title: 'openapi.generated.yaml',
                    code: _exportedOpenApi!,
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          'One-Step Client Configs & CI',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        for (final entry in configs.entries) ...[
          CopyableCodeCard(title: entry.key, code: entry.value),
          const SizedBox(height: 12),
        ],
        const CopyableCodeCard(
          title: '.github/workflows/dev-mcp-drift.yml',
          code: ciSnippet,
        ),
        if (widget.agentsGuide.isNotEmpty || widget.metaMcpConfigs.isNotEmpty) ...[
          const SizedBox(height: 18),
          const Text(
            'AI Coding Agent Integration (AGENTS.md & Meta-MCP)',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          const Text(
            'Connect AI coding agents to `dev-mcp mcp` so they can inspect unstandardized codebases, register `.dev-mcp/rules.yaml` tools, regenerate, and run smoke tests autonomously.',
            style: TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 10),
          if (widget.agentsGuide.isNotEmpty) ...[
            CopyableCodeCard(title: 'AGENTS.md', code: widget.agentsGuide),
            const SizedBox(height: 12),
          ],
          for (final entry in widget.metaMcpConfigs.entries) ...[
            CopyableCodeCard(title: entry.key, code: entry.value),
            const SizedBox(height: 12),
          ],
        ],
      ],
    );
  }

  Widget _buildDriftDiffCard(Map<String, dynamic> drift) {
    final added = (drift['added'] as List<dynamic>? ?? const []);
    final removed = (drift['removed'] as List<dynamic>? ?? const []);
    final modified = (drift['modified'] as List<dynamic>? ?? const []);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF090D16),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFF59E0B)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              StatusPill(label: '+ ${added.length} Added', color: const Color(0xFF10B981)),
              StatusPill(label: '- ${removed.length} Removed', color: const Color(0xFFEF4444)),
              StatusPill(label: '~ ${modified.length} Modified', color: const Color(0xFFF59E0B)),
            ],
          ),
          const SizedBox(height: 8),
          for (final item in added.whereType<Map>())
            Text('+ ${item['method']} ${item['path']} (${item['toolName']})',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFF34D399))),
          for (final item in removed.whereType<Map>())
            Text('- ${item['method']} ${item['path']} (${item['toolName']})',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFFF87171))),
          for (final item in modified.whereType<Map>())
            Text('~ ${(item['current'] as Map?)?['method']} ${(item['current'] as Map?)?['path']}: ${(item['reasons'] as List?)?.join(', ') ?? ''}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFFFBBF24))),
        ],
      ),
    );
  }
}
