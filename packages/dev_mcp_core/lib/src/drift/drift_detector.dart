import '../models/capability_report.dart';
import '../models/drift_report.dart';

/// Compares a locked CapabilityReport against a fresh scan to detect API drift.
class DriftDetector {
  DriftReport compare({
    required CapabilityReport locked,
    required CapabilityReport current,
  }) {
    final prevById = {for (final op in locked.operations) op.id: op};
    final currById = {for (final op in current.operations) op.id: op};

    final added = <CapabilityOperation>[];
    final removed = <CapabilityOperation>[];
    final modified = <OperationModification>[];

    for (final op in current.operations) {
      final prev = prevById[op.id];
      if (prev == null) {
        added.add(op);
      } else if (prev.fingerprint != op.fingerprint) {
        final reasons = <String>[];
        if (prev.parameters.length != op.parameters.length) {
          reasons.add(
            'Parameter count changed (${prev.parameters.length} -> ${op.parameters.length})',
          );
        } else {
          reasons.add('Operation signature or parameters changed');
        }
        modified.add(
          OperationModification(
            previous: prev,
            current: op,
            reasons: reasons,
          ),
        );
      }
    }

    for (final prev in locked.operations) {
      if (!currById.containsKey(prev.id)) {
        removed.add(prev);
      }
    }

    return DriftReport(
      added: added,
      removed: removed,
      modified: modified,
    );
  }
}
