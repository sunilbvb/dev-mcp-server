import '../models/capability_report.dart';
import '../scanners/scanner_utils.dart';

/// Groups raw endpoint operations into task-focused MCP workflow tools (e.g. `manage_notes`).
class WorkflowGrouper {
  static const Set<String> _ignoredPrefixes = {'api', 'v1', 'v2', 'v3'};

  List<ToolGroup> group(List<CapabilityOperation> operations) {
    final buckets = <String, List<CapabilityOperation>>{};

    for (final op in operations) {
      final resource = _primaryResource(op.path);
      buckets.putIfAbsent(resource, () => []).add(op);
    }

    final groups = <ToolGroup>[];
    for (final entry in buckets.entries) {
      final resource = entry.key;
      final ops = entry.value;
      final groupId = 'group_$resource';
      final hasWrite = ops.any((o) => o.safety != OperationSafety.readOnly);
      final toolName = hasWrite ? 'manage_$resource' : 'read_$resource';
      final summaryList = ops.map((o) => '${o.method} ${o.path}').join(', ');

      groups.add(
        ToolGroup(
          id: groupId,
          name: toolName,
          description:
              'Workflow tool for $resource (${ops.length} operations: $summaryList).',
          operationIds: ops.map((o) => o.id).toList(),
          enabled: ops.any((o) => o.enabled),
        ),
      );
    }

    groups.sort((a, b) => a.name.compareTo(b.name));
    return groups;
  }

  String _primaryResource(String routePath) {
    if (routePath.startsWith('cli://melos/') ||
        routePath.startsWith('inspect://melos/')) {
      return 'melos_workspace';
    }
    if (routePath.startsWith('cli://flutter/') ||
        routePath.startsWith('inspect://flutter/')) {
      return 'flutter_toolchain';
    }
    if (routePath.startsWith('cli://dart/') ||
        routePath.startsWith('inspect://dart/')) {
      return 'dart_toolchain';
    }
    if (routePath.startsWith('cli://rules/') ||
        routePath.startsWith('inspect://rules/')) {
      return 'custom_rules';
    }
    if (routePath.startsWith('inspect://')) return 'workspace_inspect';
    if (routePath.startsWith('cli://')) return 'cli_commands';
    if (routePath.startsWith('db://')) return 'database';
    final segments = normalizeRoutePath(routePath)
        .split('/')
        .where((s) => s.isNotEmpty)
        .where((s) => !_ignoredPrefixes.contains(s.toLowerCase()))
        .where((s) => !s.startsWith(':') && !s.startsWith('{'))
        .toList();
    if (segments.isEmpty) return 'root';
    return toSnakeCase(segments.first);
  }
}
