import '../models/capability_report.dart';

/// Classifies discovered operations by risk and applies safe-by-default exposure rules.
class SafetyClassifier {
  static final RegExp _destructivePathPattern = RegExp(
    r'(^|/|_)(delete|remove|destroy|drop|purge|truncate|reset|wipe|revoke)(/|_|$)',
    caseSensitive: false,
  );

  static final RegExp _adminPathPattern = RegExp(
    r'(^|/)(admin|internal|system|debug|sudo)(/|$)',
    caseSensitive: false,
  );

  static final RegExp _readOnlyCliPattern = RegExp(
    r'(test|lint|check|status|info|version|help|list|inspect|analyze|typecheck|fmt|format)',
    caseSensitive: false,
  );

  CapabilityOperation classify(CapabilityOperation op) {
    final method = op.method.toUpperCase();
    final reasons = <String>[...op.riskReasons];
    var safety = OperationSafety.write;

    if (method == 'DELETE') {
      safety = OperationSafety.destructive;
      reasons.add('HTTP DELETE method mutates or removes data');
    } else if (_destructivePathPattern.hasMatch(op.path) ||
        _destructivePathPattern.hasMatch(op.toolName)) {
      safety = OperationSafety.destructive;
      reasons.add('Route or action name suggests destructive behavior');
    } else if (method == 'GET' ||
        method == 'HEAD' ||
        method == 'OPTIONS' ||
        method == 'QUERY' ||
        method == 'INSPECT') {
      safety = OperationSafety.readOnly;
    } else if (method == 'CLI') {
      if (op.source == OperationSource.rules &&
          op.safety == OperationSafety.readOnly) {
        safety = OperationSafety.readOnly;
      } else if (_readOnlyCliPattern.hasMatch(op.toolName)) {
        safety = OperationSafety.readOnly;
      } else {
        safety = OperationSafety.write;
        reasons.add('CLI script can modify files or start processes');
      }
    } else if (method == 'HANDLER' || method == 'DEVLOOP') {
      if (op.safety == OperationSafety.readOnly) {
        safety = OperationSafety.readOnly;
      } else if (op.safety == OperationSafety.destructive) {
        safety = OperationSafety.destructive;
        reasons.add('$method operation marked destructive');
      } else {
        safety = OperationSafety.write;
        reasons.add('$method operation executes local code or process control');
      }
    } else if (method == 'GRPC') {
      if (RegExp(r'(^|_)(get|list|find|search|fetch|health|check|read)(_|$)',
              caseSensitive: false)
          .hasMatch(op.toolName)) {
        safety = OperationSafety.readOnly;
      } else {
        safety = OperationSafety.write;
        reasons.add('gRPC RPC call can create or modify remote state');
      }
    } else if (op.source == OperationSource.rules &&
        op.safety == OperationSafety.readOnly) {
      safety = OperationSafety.readOnly;
    } else {
      safety = OperationSafety.write;
      reasons.add('HTTP $method can create or modify state');
    }

    if (_adminPathPattern.hasMatch(op.path)) {
      if (safety == OperationSafety.write) {
        safety = OperationSafety.destructive;
      }
      reasons.add('Admin/internal route prefix detected');
    }

    if (op.authHints.isNotEmpty) {
      reasons.add('Auth dependency detected (${op.authHints.join(', ')})');
    }

    // Safe by default: only read-only non-admin operations are auto-enabled.
    final isSafeAutoEnable =
        safety == OperationSafety.readOnly && !_adminPathPattern.hasMatch(op.path);

    return op.copyWith(
      safety: safety,
      enabled: isSafeAutoEnable,
      requiresConfirmation: safety == OperationSafety.destructive,
      riskReasons: reasons.toSet().toList(),
    );
  }
}
