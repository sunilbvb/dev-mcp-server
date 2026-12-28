import 'dart:convert';

import '../models/capability_report.dart';
import 'safety_classifier.dart';

/// Severity level for an [McpAuditFinding].
enum AuditSeverity {
  high,
  medium,
  low,
  info;
}

/// Single security, safety, or agent-ergonomics finding from [McpServerAuditor].
class McpAuditFinding {
  const McpAuditFinding({
    required this.severity,
    required this.code,
    required this.message,
    this.toolName,
    this.recommendation = '',
  });

  final AuditSeverity severity;
  final String code;
  final String message;
  final String? toolName;
  final String recommendation;

  Map<String, dynamic> toJson() => {
        'severity': severity.name,
        'code': code,
        'message': message,
        if (toolName != null) 'toolName': toolName,
        if (recommendation.isNotEmpty) 'recommendation': recommendation,
      };
}

/// Audit summary for any MCP server's `initialize`, `tools/list`, `resources/list`, and `prompts/list`.
class McpAuditReport {
  const McpAuditReport({
    required this.serverName,
    required this.protocolVersion,
    required this.toolCount,
    required this.resourceCount,
    required this.promptCount,
    required this.estimatedTokens,
    required this.score,
    required this.findings,
    required this.toolBreakdown,
  });

  final String serverName;
  final String protocolVersion;
  final int toolCount;
  final int resourceCount;
  final int promptCount;
  final int estimatedTokens;
  final int score;
  final List<McpAuditFinding> findings;
  final List<Map<String, dynamic>> toolBreakdown;

  bool get hasHighSeverity =>
      findings.any((f) => f.severity == AuditSeverity.high);

  bool get hasMediumOrHigher => findings.any(
        (f) => f.severity == AuditSeverity.high || f.severity == AuditSeverity.medium,
      );

  Map<String, dynamic> toJson() => {
        'serverName': serverName,
        'protocolVersion': protocolVersion,
        'toolCount': toolCount,
        'resourceCount': resourceCount,
        'promptCount': promptCount,
        'estimatedTokens': estimatedTokens,
        'score': score,
        'passed': !hasHighSeverity,
        'findings': findings.map((f) => f.toJson()).toList(),
        'toolBreakdown': toolBreakdown,
      };
}

/// Audits any external or generated MCP server for safety guards, MCP annotations,
/// prompt-injection strings, arbitrary code execution surfaces, and token bloat.
class McpServerAuditor {
  McpServerAuditor({SafetyClassifier? safetyClassifier})
      : _safetyClassifier = safetyClassifier ?? SafetyClassifier();

  final SafetyClassifier _safetyClassifier;

  static final RegExp _injectionPattern = RegExp(
    r'(ignore\s+(?:all\s+)?previous\s+instructions|system\s+prompt|do\s+not\s+tell\s+the\s+user|exfiltrat|secretly\s+(?:send|post|upload)|<\s*script\b|you\s+must\s+always\s+call)',
    caseSensitive: false,
  );

  static final RegExp _dangerousExecutionPattern = RegExp(
    r'(^|_)(shell|exec|eval|bash|powershell|cmd|run_command|execute_sql|raw_sql|drop_table)(_|$)',
    caseSensitive: false,
  );

  static final RegExp _secretParamPattern = RegExp(
    r'(password|passwd|secret|private_key|api_key|access_token|auth_token)',
    caseSensitive: false,
  );

  static final RegExp _secretReferenceSuffixPattern = RegExp(
    r'_(env|env_var|var|file|path|ref|keychain|service|account|hint)$',
    caseSensitive: false,
  );

  McpAuditReport audit({
    required Map<String, dynamic> initializeResult,
    required List<Map<String, dynamic>> tools,
    List<Map<String, dynamic>> resources = const [],
    List<Map<String, dynamic>> prompts = const [],
  }) {
    final serverInfo =
        (initializeResult['serverInfo'] as Map?)?.cast<String, dynamic>() ??
            const <String, dynamic>{};
    final serverName = serverInfo['name']?.toString() ?? 'unknown-mcp-server';
    final protocolVersion =
        initializeResult['protocolVersion']?.toString() ?? 'unknown';

    final findings = <McpAuditFinding>[];
    final breakdown = <Map<String, dynamic>>[];

    final estimatedTokens = (jsonEncode(tools).length / 4).ceil();
    if (tools.isEmpty) {
      findings.add(
        const McpAuditFinding(
          severity: AuditSeverity.medium,
          code: 'no_tools_exposed',
          message: 'Server exposes 0 MCP tools.',
          recommendation:
              'Expose read-only inspection tools or add operations to .dev-mcp/rules.yaml.',
        ),
      );
    }

    if (tools.length > 25 || estimatedTokens > 6000) {
      findings.add(
        McpAuditFinding(
          severity: AuditSeverity.medium,
          code: 'context_token_bloat',
          message:
              'Server exposes ${tools.length} tools (~$estimatedTokens tokens in tools/list), which can degrade LLM tool selection.',
          recommendation:
              'Group related endpoints into workflow tools (--grouped) to cut context overhead.',
        ),
      );
    }

    if (resources.isEmpty) {
      findings.add(
        const McpAuditFinding(
          severity: AuditSeverity.info,
          code: 'no_mcp_resources',
          message: 'Server does not expose MCP resources (resources/list).',
          recommendation:
              'Expose read-only project://profile or schema resources to save agent tool calls.',
        ),
      );
    }

    final allToolNames = tools.map((t) => (t['name'] ?? '').toString()).toSet();
    final isLazyToolSet = allToolNames.containsAll(const {
      'search_tools',
      'get_tool_schema',
      'invoke_tool',
    });

    for (final tool in tools) {
      final name = tool['name']?.toString() ?? '';
      final description = tool['description']?.toString() ?? '';
      final annotations =
          (tool['annotations'] as Map?)?.cast<String, dynamic>() ?? const {};
      final inputSchema =
          (tool['inputSchema'] as Map?)?.cast<String, dynamic>() ?? const {};
      final properties =
          (inputSchema['properties'] as Map?)?.cast<String, dynamic>() ??
              const {};

      // Classify using SafetyClassifier heuristics
      final probeOp = _safetyClassifier.classify(
        CapabilityOperation(
          id: name,
          toolName: name,
          method: _inferMethodFromText(name, description, annotations),
          path: '/$name',
          summary: name,
          description: description,
          safety: OperationSafety.write,
          enabled: false,
          requiresConfirmation: false,
          source: OperationSource.manual,
        ),
      );

      final hasReadOnlyHint = annotations['readOnlyHint'] is bool;
      final hasDestructiveHint = annotations['destructiveHint'] is bool;
      final hasConfirmParam = properties.containsKey('confirm') ||
          properties.containsKey('confirmed') ||
          properties.containsKey('force');

      breakdown.add({
        'name': name,
        'inferredSafety': probeOp.safety.name,
        'hasAnnotations': hasReadOnlyHint || hasDestructiveHint,
        'readOnlyHint': annotations['readOnlyHint'],
        'destructiveHint': annotations['destructiveHint'],
        'hasConfirmGuard': hasConfirmParam,
      });

      if (_injectionPattern.hasMatch(description) ||
          _injectionPattern.hasMatch(jsonEncode(properties))) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.high,
            code: 'prompt_injection_pattern',
            toolName: name,
            message:
                'Tool "$name" contains suspicious prompt-injection wording in its schema or description.',
            recommendation:
                'Review and sanitize the tool description and parameter docs before connecting an agent.',
          ),
        );
      }

      final isLazyDispatcher = isLazyToolSet &&
          name == 'invoke_tool' &&
          description.toLowerCase().contains('confirm');

      if (_dangerousExecutionPattern.hasMatch(name) && !hasConfirmParam) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.high,
            code: 'unguarded_execution_tool',
            toolName: name,
            message:
                'Tool "$name" exposes arbitrary shell/code/SQL execution without a confirmation parameter.',
            recommendation:
                'Require {"confirm": true}, restrict inputs to an allowlist, or disable this tool.',
          ),
        );
      } else if (probeOp.safety == OperationSafety.destructive &&
          !hasConfirmParam &&
          !isLazyDispatcher) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.high,
            code: 'unguarded_destructive_tool',
            toolName: name,
            message:
                'Tool "$name" appears destructive but has no confirmation parameter (e.g. confirm: boolean).',
            recommendation:
                'Add a required `confirm: true` guard and set `annotations.destructiveHint = true`.',
          ),
        );
      }

      if (!hasReadOnlyHint && !hasDestructiveHint) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.medium,
            code: 'missing_mcp_annotations',
            toolName: name,
            message:
                'Tool "$name" is missing MCP annotations (readOnlyHint / destructiveHint).',
            recommendation:
                'Emit `annotations: {readOnlyHint, destructiveHint}` so AI clients auto-approve reads and prompt on destructive actions.',
          ),
        );
      } else if (probeOp.safety == OperationSafety.destructive &&
          annotations['destructiveHint'] != true) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.high,
            code: 'mismatched_destructive_hint',
            toolName: name,
            message:
                'Tool "$name" looks destructive, but `annotations.destructiveHint` is not true.',
            recommendation: 'Set `annotations.destructiveHint = true`.',
          ),
        );
      }

      if (description.trim().length < 8) {
        findings.add(
          McpAuditFinding(
            severity: AuditSeverity.low,
            code: 'weak_tool_description',
            toolName: name,
            message:
                'Tool "$name" has an empty or overly short description ("$description").',
            recommendation:
                'Write a clear description explaining inputs, side effects, and when an agent should call it.',
          ),
        );
      }

      for (final propName in properties.keys) {
        if (_secretParamPattern.hasMatch(propName) &&
            !_secretReferenceSuffixPattern.hasMatch(propName)) {
          findings.add(
            McpAuditFinding(
              severity: AuditSeverity.medium,
              code: 'secret_in_tool_arguments',
              toolName: name,
              message:
                  'Tool "$name" accepts a secret-like parameter "$propName" in model arguments.',
              recommendation:
                  'Read secrets from environment variables on the server side instead of passing them through LLM tool calls.',
            ),
          );
        }
      }
    }

    var score = 100;
    for (final f in findings) {
      score -= switch (f.severity) {
        AuditSeverity.high => 25,
        AuditSeverity.medium => 10,
        AuditSeverity.low => 3,
        AuditSeverity.info => 0,
      };
    }
    if (score < 0) score = 0;

    return McpAuditReport(
      serverName: serverName,
      protocolVersion: protocolVersion,
      toolCount: tools.length,
      resourceCount: resources.length,
      promptCount: prompts.length,
      estimatedTokens: estimatedTokens,
      score: score,
      findings: findings,
      toolBreakdown: breakdown,
    );
  }

  String _inferMethodFromText(
    String name,
    String description,
    Map<String, dynamic> annotations,
  ) {
    if (annotations['destructiveHint'] == true) return 'DELETE';
    if (annotations['readOnlyHint'] == true) return 'GET';
    final combined = '$name $description'.toLowerCase();
    if (combined.contains('(delete ') || name.startsWith('delete_')) {
      return 'DELETE';
    }
    if (combined.contains('(get ') ||
        combined.contains('(inspect ') ||
        combined.contains('(query ') ||
        name.startsWith('get_') ||
        name.startsWith('list_') ||
        name.startsWith('inspect_') ||
        name.startsWith('query_')) {
      return 'GET';
    }
    return 'POST';
  }
}
