import 'package:dev_mcp_core/models.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_badges.dart';

class CapabilityReportTab extends StatefulWidget {
  const CapabilityReportTab({
    super.key,
    required this.report,
    required this.onReportChanged,
    this.onScaffoldSuggestion,
    this.onAddCustomRule,
  });

  final CapabilityReport report;
  final ValueChanged<CapabilityReport> onReportChanged;
  final Future<void> Function(StructureSuggestion suggestion)?
      onScaffoldSuggestion;
  final Future<void> Function()? onAddCustomRule;

  @override
  State<CapabilityReportTab> createState() => _CapabilityReportTabState();
}

class _CapabilityReportTabState extends State<CapabilityReportTab> {
  String _search = '';
  OperationSafety? _safetyFilter;
  bool _onlyEnabled = false;
  bool _showSuggestions = false;

  @override
  Widget build(BuildContext context) {
    final report = widget.report;
    final summary = report.summary;

    final filtered = report.operations.where((op) {
      if (_safetyFilter != null && op.safety != _safetyFilter) return false;
      if (_onlyEnabled && !op.enabled) return false;
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        return op.path.toLowerCase().contains(q) ||
            op.toolName.toLowerCase().contains(q) ||
            op.summary.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _MetricCard(
              title: 'Total Discovered',
              value: '${summary.total}',
              color: const Color(0xFF60A5FA),
              icon: Icons.radar_rounded,
            ),
            _MetricCard(
              title: 'Read-Only (Safe)',
              value: '${summary.readOnly}',
              color: const Color(0xFF10B981),
              icon: Icons.visibility_rounded,
            ),
            _MetricCard(
              title: 'Write',
              value: '${summary.write}',
              color: const Color(0xFFF59E0B),
              icon: Icons.edit_note_rounded,
            ),
            _MetricCard(
              title: 'Destructive',
              value: '${summary.destructive}',
              color: const Color(0xFFEF4444),
              icon: Icons.warning_amber_rounded,
            ),
            _MetricCard(
              title: 'Enabled to Expose',
              value: '${summary.enabled}',
              color: const Color(0xFFA78BFA),
              icon: Icons.check_circle_outline_rounded,
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (report.envRequirements.isNotEmpty) _buildEnvAuditBanner(report),
        if (report.profile != null &&
            (report.profile!.configRequirements.isNotEmpty ||
                report.profile!.packages.length > 1 ||
                report.profile!.architectureHints.isNotEmpty)) ...[
          const SizedBox(height: 12),
          _buildStackReadinessBanner(report.profile!),
        ],
        if (report.profile != null &&
            report.profile!.suggestions.isNotEmpty &&
            (report.operations.isEmpty || _showSuggestions)) ...[
          const SizedBox(height: 12),
          _buildStructureSuggestionsSection(report.profile!),
        ],
        const SizedBox(height: 16),
        _buildFilterToolbar(report),
        const SizedBox(height: 14),
        if (filtered.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  report.operations.isEmpty
                      ? 'No MCP capabilities discovered yet. Choose a suggested structure above (or add .dev-mcp/rules.yaml / openapi.yaml) to scaffold and scan.'
                      : 'No capabilities match the current filter.',
                  style: const TextStyle(color: Color(0xFF94A3B8)),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          )
        else
          ...filtered.map((op) => _OperationCard(
                operation: op,
                onChanged: (updated) => _updateOperation(updated),
              )),
      ],
    );
  }

  Widget _buildEnvAuditBanner(CapabilityReport report) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF1E3A5F)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.shield_outlined, color: Color(0xFF38BDF8), size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Secret-Safe Env Audit (values are never read or stored)',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: report.envRequirements
                      .map(
                        (e) => StatusPill(
                          label: '${e.name} (${e.sourceFile})',
                          color: e.isSecretLike
                              ? const Color(0xFFF59E0B)
                              : const Color(0xFF94A3B8),
                          icon: e.isSecretLike ? Icons.key_rounded : null,
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStackReadinessBanner(ProjectProfile profile) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF1E293B)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.architecture_rounded,
                color: Color(0xFF38BDF8),
                size: 20,
              ),
              const SizedBox(width: 10),
              const Text(
                'Tech Stack, Workspace & Required Configurations',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const Spacer(),
              if (profile.suggestions.isNotEmpty &&
                  widget.report.operations.isNotEmpty)
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _showSuggestions = !_showSuggestions),
                  icon: Icon(
                    _showSuggestions
                        ? Icons.expand_less_rounded
                        : Icons.auto_fix_high_rounded,
                    size: 16,
                  ),
                  label: Text(
                    _showSuggestions
                        ? 'Hide Structure Suggestions'
                        : 'Suggested Structures (${profile.suggestions.length})',
                  ),
                ),
            ],
          ),
          if (profile.architectureHints.isNotEmpty ||
              profile.packages.length > 1) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final hint in profile.architectureHints)
                  StatusPill(
                    label: hint,
                    color: const Color(0xFFA78BFA),
                    icon: Icons.layers_outlined,
                  ),
                if (profile.packages.length > 1)
                  StatusPill(
                    label: '${profile.packages.length} workspace packages',
                    color: const Color(0xFF38BDF8),
                    icon: Icons.workspaces_outline,
                  ),
              ],
            ),
          ],
          if (profile.configRequirements.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: profile.configRequirements.map((req) {
                final color = req.satisfied
                    ? const Color(0xFF10B981)
                    : (req.required
                        ? const Color(0xFFEF4444)
                        : const Color(0xFFF59E0B));
                return Tooltip(
                  message: req.details,
                  child: StatusPill(
                    label:
                        '${req.satisfied ? "OK" : (req.required ? "Missing" : "Optional")}: ${req.name}',
                    color: color,
                    icon: req.satisfied
                        ? Icons.check_circle_outline_rounded
                        : Icons.warning_amber_rounded,
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStructureSuggestionsSection(ProjectProfile profile) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF0284C7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.auto_fix_high_rounded, color: Color(0xFF38BDF8)),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Suggested MCP-Ready Structures & Non-Invasive Adapters',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final note in profile.readinessNotes)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                note,
                style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13),
              ),
            ),
          const SizedBox(height: 10),
          for (final suggestion in profile.suggestions)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                suggestion.title,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              StatusPill(
                                label: suggestion.stack,
                                color: const Color(0xFF38BDF8),
                              ),
                              if (suggestion.recommended)
                                const StatusPill(
                                  label: 'Recommended',
                                  color: Color(0xFF10B981),
                                  icon: Icons.star_outline_rounded,
                                ),
                              if (suggestion.isNonInvasive)
                                const StatusPill(
                                  label: 'Non-Invasive',
                                  color: Color(0xFFA78BFA),
                                  icon: Icons.shield_outlined,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          onPressed: widget.onScaffoldSuggestion == null
                              ? null
                              : () => widget.onScaffoldSuggestion!(suggestion),
                          icon: const Icon(Icons.create_new_folder_outlined,
                              size: 16),
                          label: const Text('Preview & Create'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      suggestion.description,
                      style: const TextStyle(
                          color: Color(0xFFCBD5E1), fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      suggestion.unlocksSummary,
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (suggestion.previewPaths.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: suggestion.previewPaths
                            .map(
                              (path) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF090D16),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                      color: const Color(0xFF1E293B)),
                                ),
                                child: Text(
                                  path,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11,
                                    color: Color(0xFF94A3B8),
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFilterToolbar(CapabilityReport report) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: 260,
          child: TextField(
            decoration: const InputDecoration(
              hintText: 'Filter by path, tool, summary...',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        ChoiceChip(
          label: const Text('All'),
          selected: _safetyFilter == null && !_onlyEnabled,
          onSelected: (_) => setState(() {
            _safetyFilter = null;
            _onlyEnabled = false;
          }),
        ),
        for (final safety in OperationSafety.values)
          ChoiceChip(
            label: Text(safety.label),
            selected: _safetyFilter == safety,
            onSelected: (selected) => setState(
              () => _safetyFilter = selected ? safety : null,
            ),
          ),
        FilterChip(
          label: const Text('Enabled only'),
          selected: _onlyEnabled,
          onSelected: (v) => setState(() => _onlyEnabled = v),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () => _applyPreset(
            (op) => op.safety == OperationSafety.readOnly,
          ),
          icon: const Icon(Icons.verified_user_outlined, size: 16),
          label: const Text('Safe Defaults (Read-Only)'),
        ),
        OutlinedButton.icon(
          onPressed: () => _applyPreset(
            (op) => op.safety != OperationSafety.destructive,
          ),
          icon: const Icon(Icons.bolt_rounded, size: 16),
          label: const Text('Enable Read + Write'),
        ),
        TextButton(
          onPressed: () => _applyPreset((_) => false),
          child: const Text('Disable All'),
        ),
        if (widget.onAddCustomRule != null)
          FilledButton.tonalIcon(
            onPressed: widget.onAddCustomRule,
            icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
            label: const Text('+ Custom Rule / Handler'),
          ),
      ],
    );
  }

  void _applyPreset(bool Function(CapabilityOperation op) predicate) {
    final updatedOps = widget.report.operations
        .map((op) => op.copyWith(enabled: predicate(op)))
        .toList();
    widget.onReportChanged(widget.report.copyWith(operations: updatedOps));
  }

  void _updateOperation(CapabilityOperation updated) {
    final updatedOps = widget.report.operations
        .map((op) => op.id == updated.id ? updated : op)
        .toList();
    widget.onReportChanged(widget.report.copyWith(operations: updatedOps));
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.title,
    required this.value,
    required this.color,
    required this.icon,
  });

  final String title;
  final String value;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 190,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF1F2937)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OperationCard extends StatelessWidget {
  const _OperationCard({
    required this.operation,
    required this.onChanged,
  });

  final CapabilityOperation operation;
  final ValueChanged<CapabilityOperation> onChanged;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final sColor = safetyColor(op.safety);
    final mColor = methodColor(op.method);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        leading: Switch(
          value: op.enabled,
          onChanged: (v) => onChanged(op.copyWith(enabled: v)),
        ),
        title: Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            StatusPill(label: op.method, color: mColor),
            SelectableText(
              op.path,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            StatusPill(label: op.safety.label, color: sColor),
            if (op.requiresConfirmation)
              const StatusPill(
                label: 'Confirm Guard',
                color: Color(0xFFEF4444),
                icon: Icons.lock_outline_rounded,
              ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Tool: ${op.toolName}  •  ${op.summary}  •  ${op.sourceFile}:${op.sourceLine}',
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8)),
          ),
        ),
        children: [
          const Divider(height: 18),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: op.toolName,
                  decoration: const InputDecoration(
                    labelText: 'MCP Tool Name',
                    isDense: true,
                  ),
                  onChanged: (v) => onChanged(op.copyWith(toolName: v.trim())),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: TextFormField(
                  initialValue: op.description,
                  decoration: const InputDecoration(
                    labelText: 'LLM Tool Description',
                    isDense: true,
                  ),
                  onChanged: (v) => onChanged(op.copyWith(description: v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Checkbox(
                value: op.requiresConfirmation,
                onChanged: (v) =>
                    onChanged(op.copyWith(requiresConfirmation: v ?? false)),
              ),
              const Text(
                'Require explicit {"confirm": true} argument before executing',
                style: TextStyle(fontSize: 13),
              ),
            ],
          ),
          if (op.riskReasons.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: op.riskReasons
                  .map(
                    (r) => StatusPill(
                      label: r,
                      color: const Color(0xFFF59E0B),
                      icon: Icons.info_outline_rounded,
                    ),
                  )
                  .toList(),
            ),
          ],
          if (op.parameters.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Extracted Parameters',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: op.parameters
                  .map(
                    (p) => Chip(
                      label: Text(
                        '${p.name} (${p.location.name}, ${p.type}${p.required ? ', required' : ''})',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}
