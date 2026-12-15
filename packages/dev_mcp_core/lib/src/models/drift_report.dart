import 'capability_report.dart';

/// Describes a single modified operation between two scans.
class OperationModification {
  const OperationModification({
    required this.previous,
    required this.current,
    required this.reasons,
  });

  final CapabilityOperation previous;
  final CapabilityOperation current;
  final List<String> reasons;

  Map<String, dynamic> toJson() => {
        'id': current.id,
        'method': current.method,
        'path': current.path,
        'reasons': reasons,
      };
}

/// Comparison result between a locked report and a fresh project scan.
class DriftReport {
  const DriftReport({
    required this.added,
    required this.removed,
    required this.modified,
  });

  final List<CapabilityOperation> added;
  final List<CapabilityOperation> removed;
  final List<OperationModification> modified;

  bool get hasDrift =>
      added.isNotEmpty || removed.isNotEmpty || modified.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'hasDrift': hasDrift,
        'addedCount': added.length,
        'removedCount': removed.length,
        'modifiedCount': modified.length,
        'added': added.map((o) => o.toJson()).toList(),
        'removed': removed.map((o) => o.toJson()).toList(),
        'modified': modified.map((m) => m.toJson()).toList(),
      };

  factory DriftReport.fromJson(Map<String, dynamic> json) {
    return DriftReport(
      added: (json['added'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(CapabilityOperation.fromJson)
          .toList(),
      removed: (json['removed'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(CapabilityOperation.fromJson)
          .toList(),
      modified: const [],
    );
  }
}
