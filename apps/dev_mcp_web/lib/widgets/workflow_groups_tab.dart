import 'package:dev_mcp_core/models.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_badges.dart';

class WorkflowGroupsTab extends StatelessWidget {
  const WorkflowGroupsTab({
    super.key,
    required this.report,
    required this.onReportChanged,
  });

  final CapabilityReport report;
  final ValueChanged<CapabilityReport> onReportChanged;

  @override
  Widget build(BuildContext context) {
    final opsById = {for (final op in report.operations) op.id: op};

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Column(
            children: [
              SwitchListTile(
                value: report.useGroupedTools,
                onChanged: (v) =>
                    onReportChanged(report.copyWith(useGroupedTools: v)),
                title: const Text(
                  'Expose Task-Grouped Workflow Tools (Recommended for large APIs)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Combines related endpoints (e.g. GET/POST/DELETE /notes) into a single tool like manage_notes(action, ...) so models choose tools reliably.',
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                value: report.useLazyTools,
                onChanged: (v) =>
                    onReportChanged(report.copyWith(useLazyTools: v)),
                title: const Text(
                  'Lazy Tool Discovery Mode (--lazy-tools)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Exposes 3 constant-overhead meta-tools (search_tools, get_tool_schema, invoke_tool) to keep context token cost minimal on huge codebases.',
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                value: report.includeDevLoop,
                onChanged: (v) =>
                    onReportChanged(report.copyWith(includeDevLoop: v)),
                title: const Text(
                  'Coding-Agent Dev-Loop Profile (--profile coding-agent)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Adds git_changed_packages, test_affected, app_start / app_logs / app_stop, and verify_live_contract tools for active coding loops.',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        for (final group in report.groups)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Switch(
                        value: group.enabled,
                        onChanged: (v) =>
                            _updateGroup(group.copyWith(enabled: v)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextFormField(
                          initialValue: group.name,
                          decoration: const InputDecoration(
                            labelText: 'Workflow Tool Name',
                            isDense: true,
                          ),
                          onChanged: (v) =>
                              _updateGroup(group.copyWith(name: v.trim())),
                        ),
                      ),
                      const SizedBox(width: 12),
                      StatusPill(
                        label: '${group.operationIds.length} operations',
                        color: const Color(0xFF60A5FA),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: group.description,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Workflow Description',
                      isDense: true,
                    ),
                    onChanged: (v) =>
                        _updateGroup(group.copyWith(description: v)),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: group.operationIds
                        .map((id) => opsById[id])
                        .whereType<CapabilityOperation>()
                        .map(
                          (op) => StatusPill(
                            label:
                                '${op.enabled ? "✓" : "○"} ${op.toolName} (${op.method} ${op.path})',
                            color: op.enabled
                                ? safetyColor(op.safety)
                                : const Color(0xFF64748B),
                          ),
                        )
                        .toList(),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  void _updateGroup(ToolGroup updated) {
    final updatedGroups = report.groups
        .map((g) => g.id == updated.id ? updated : g)
        .toList();
    onReportChanged(report.copyWith(groups: updatedGroups));
  }
}
