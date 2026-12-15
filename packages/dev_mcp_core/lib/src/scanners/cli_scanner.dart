import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Scans CLI commands and project scripts from `package.json`, `Makefile`, and Python CLIs.
class CliScanner {
  static final RegExp _makeTargetPattern = RegExp(
    r'^([A-Za-z0-9_.-]+)\s*:(?![=])(?:\s*([^#\n]*))?(?:#\s*(.*))?$',
    multiLine: true,
  );

  static final RegExp _pyCliPattern = RegExp(
    r'''@(?:[A-Za-z_][A-Za-z0-9_]*)\.(?:command|option)\s*\([^)]*\)\s*\ndef\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)''',
  );

  List<CapabilityOperation> scan(Directory rootDir) {
    final ops = <CapabilityOperation>[];
    ops.addAll(_scanPackageJsonScripts(rootDir));
    ops.addAll(_scanMakefile(rootDir));
    ops.addAll(_scanPythonCli(rootDir));
    return ops;
  }

  List<CapabilityOperation> _scanPackageJsonScripts(Directory rootDir) {
    final pkgFile = File(p.join(rootDir.path, 'package.json'));
    if (!pkgFile.existsSync()) return const [];

    try {
      final decoded = jsonDecode(pkgFile.readAsStringSync());
      if (decoded is! Map || decoded['scripts'] is! Map) return const [];
      final scripts = Map<String, dynamic>.from(decoded['scripts'] as Map);
      final ops = <CapabilityOperation>[];

      for (final entry in scripts.entries) {
        final name = entry.key;
        final cmd = entry.value.toString();
        final toolName = 'run_npm_${toSnakeCase(name)}';
        final path = 'cli://npm/$name';
        const params = [
          ParameterSpec(
            name: 'extra_args',
            location: ParameterLocation.query,
            type: 'string',
            required: false,
            description: 'Optional extra CLI flags passed after --',
          ),
        ];

        ops.add(
          CapabilityOperation(
            id: 'cli_npm_${toSnakeCase(name)}',
            toolName: toolName,
            method: 'CLI',
            path: path,
            summary: 'Run npm script "$name" ($cmd)',
            description: 'Executes npm run $name ($cmd)',
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.cli,
            parameters: params,
            sourceFile: 'package.json',
            sourceLine: 1,
            fingerprint: computeOperationFingerprint(
              method: 'CLI',
              path: path,
              parameters: params,
            ),
            metadata: {
              'executable': 'npm',
              'baseArgs': ['run', name],
              'rawCommand': cmd,
            },
          ),
        );
      }
      return ops;
    } catch (_) {
      return const [];
    }
  }

  List<CapabilityOperation> _scanMakefile(Directory rootDir) {
    final makefile = File(p.join(rootDir.path, 'Makefile'));
    if (!makefile.existsSync()) return const [];

    final content = makefile.readAsStringSync();
    final ops = <CapabilityOperation>[];
    final seen = <String>{};

    for (final match in _makeTargetPattern.allMatches(content)) {
      final target = match.group(1)!;
      if (target.startsWith('.') || !seen.add(target)) continue;
      final comment = (match.group(3) ?? '').trim();
      final line = lineNumberForOffset(content, match.start);
      final path = 'cli://make/$target';

      ops.add(
        CapabilityOperation(
          id: 'cli_make_${toSnakeCase(target)}',
          toolName: 'run_make_${toSnakeCase(target)}',
          method: 'CLI',
          path: path,
          summary: comment.isNotEmpty ? comment : 'Run Makefile target "$target"',
          description: comment.isNotEmpty
              ? '$comment (make $target)'
              : 'Executes make $target',
          safety: OperationSafety.write,
          enabled: false,
          requiresConfirmation: false,
          source: OperationSource.cli,
          sourceFile: 'Makefile',
          sourceLine: line,
          fingerprint: computeOperationFingerprint(
            method: 'CLI',
            path: path,
            parameters: const [],
          ),
          metadata: {
            'executable': 'make',
            'baseArgs': [target],
          },
        ),
      );
    }

    return ops;
  }

  List<CapabilityOperation> _scanPythonCli(Directory rootDir) {
    final pyFiles = collectSourceFiles(rootDir, extensions: {'.py'});
    final ops = <CapabilityOperation>[];

    for (final file in pyFiles) {
      final content = file.readAsStringSync();
      if (!content.contains('click') && !content.contains('typer')) continue;

      final relPath = p.relative(file.path, from: rootDir.path);
      for (final m in _pyCliPattern.allMatches(content)) {
        final fnName = m.group(1)!;
        final argsRaw = m.group(2) ?? '';
        final path = 'cli://python/$fnName';
        final params = argsRaw
            .split(',')
            .map((a) => a.trim().split(RegExp(r'[:=]')).first.trim())
            .where((n) => n.isNotEmpty && n != 'ctx')
            .map(
              (n) => ParameterSpec(
                name: n,
                location: ParameterLocation.query,
                type: 'string',
                required: false,
                description: 'CLI option --$n',
              ),
            )
            .toList();

        ops.add(
          CapabilityOperation(
            id: 'cli_py_${toSnakeCase(fnName)}',
            toolName: 'cli_${toSnakeCase(fnName)}',
            method: 'CLI',
            path: path,
            summary: 'Run Python CLI command "$fnName"',
            description: 'Executes Python CLI command $fnName in $relPath',
            safety: OperationSafety.write,
            enabled: false,
            requiresConfirmation: false,
            source: OperationSource.cli,
            parameters: params,
            sourceFile: relPath,
            sourceLine: lineNumberForOffset(content, m.start),
            fingerprint: computeOperationFingerprint(
              method: 'CLI',
              path: path,
              parameters: params,
            ),
            metadata: {
              'executable': 'python3',
              'baseArgs': [relPath, fnName],
            },
          ),
        );
      }
    }
    return ops;
  }
}
