import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';

/// Scans `.env*` files for variable names ONLY. Never stores or exposes secret values.
class EnvScanner {
  static const List<String> _envFileNames = [
    '.env.example',
    '.env.template',
    '.env.sample',
    '.env',
    '.env.local',
  ];

  static final RegExp _secretPattern = RegExp(
    r'(KEY|SECRET|TOKEN|PASS|PWD|AUTH|CREDENTIAL|PRIVATE|DSN|DATABASE_URL)',
    caseSensitive: false,
  );

  static final RegExp _keyLinePattern = RegExp(
    r'^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=',
  );

  List<EnvRequirement> scan(Directory rootDir) {
    final seen = <String>{};
    final requirements = <EnvRequirement>[];

    for (final fileName in _envFileNames) {
      final file = File(p.join(rootDir.path, fileName));
      if (!file.existsSync()) continue;

      final lines = file.readAsLinesSync();
      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
        final match = _keyLinePattern.firstMatch(trimmed);
        if (match == null) continue;
        final key = match.group(1)!;
        if (!seen.add(key)) continue;

        requirements.add(
          EnvRequirement(
            name: key,
            sourceFile: fileName,
            isSecretLike: _secretPattern.hasMatch(key),
          ),
        );
      }
    }

    return requirements;
  }
}
