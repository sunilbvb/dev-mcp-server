import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/capability_report.dart';
import 'scanner_utils.dart';

/// Scans SQL DDL (`CREATE TABLE`) and Prisma (`model`) files to expose safe schema & query capabilities.
class DbSchemaScanner {
  static final RegExp _sqlTablePattern = RegExp(
    r'CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[`"\[]?([A-Za-z_][A-Za-z0-9_.]*)[`"\]]?\s*\(([\s\S]*?)\)\s*;',
    caseSensitive: false,
  );

  static final RegExp _prismaModelPattern = RegExp(
    r'model\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{([\s\S]*?)\}',
  );

  static const Set<String> _sqlKeywords = {
    'PRIMARY',
    'FOREIGN',
    'CONSTRAINT',
    'UNIQUE',
    'CHECK',
    'INDEX',
    'KEY',
  };

  List<CapabilityOperation> scan(Directory rootDir) {
    final ops = <CapabilityOperation>[];
    ops.addAll(_scanSqlFiles(rootDir));
    ops.addAll(_scanPrismaFiles(rootDir));
    return ops;
  }

  List<CapabilityOperation> _scanSqlFiles(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.sql'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = file.readAsStringSync();
      final relPath = p.relative(file.path, from: rootDir.path);

      for (final m in _sqlTablePattern.allMatches(content)) {
        final rawTable = m.group(1)!.split('.').last;
        final body = m.group(2)!;
        final line = lineNumberForOffset(content, m.start);
        final columns = _parseSqlColumns(body);
        ops.add(_buildTableQueryOp(
          table: rawTable,
          columns: columns,
          sourceFile: relPath,
          sourceLine: line,
        ));
      }
    }
    return ops;
  }

  List<CapabilityOperation> _scanPrismaFiles(Directory rootDir) {
    final files = collectSourceFiles(rootDir, extensions: {'.prisma'});
    final ops = <CapabilityOperation>[];

    for (final file in files) {
      final content = file.readAsStringSync();
      final relPath = p.relative(file.path, from: rootDir.path);

      for (final m in _prismaModelPattern.allMatches(content)) {
        final modelName = m.group(1)!;
        final body = m.group(2)!;
        final line = lineNumberForOffset(content, m.start);
        final columns = _parsePrismaFields(body);
        ops.add(_buildTableQueryOp(
          table: modelName,
          columns: columns,
          sourceFile: relPath,
          sourceLine: line,
        ));
      }
    }
    return ops;
  }

  List<({String name, String type})> _parseSqlColumns(String body) {
    final cols = <({String name, String type})>[];
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim().replaceAll(RegExp(r',$'), '');
      if (line.isEmpty || line.startsWith('--')) continue;
      final firstToken = line.split(RegExp(r'\s+')).first.replaceAll(RegExp(r'[`"\[\]]'), '');
      if (_sqlKeywords.contains(firstToken.toUpperCase())) continue;

      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final colName = firstToken;
      final colType = _sqlTypeToJsonType(parts[1]);
      cols.add((name: colName, type: colType));
    }
    return cols;
  }

  List<({String name, String type})> _parsePrismaFields(String body) {
    final cols = <({String name, String type})>[];
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('//') || line.startsWith('@@')) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final name = parts[0];
      final rawType = parts[1].replaceAll(RegExp(r'[?\[\]]'), '');
      cols.add((name: name, type: _prismaTypeToJsonType(rawType)));
    }
    return cols;
  }

  CapabilityOperation _buildTableQueryOp({
    required String table,
    required List<({String name, String type})> columns,
    required String sourceFile,
    required int sourceLine,
  }) {
    final snakeTable = toSnakeCase(table);
    final path = 'db://$snakeTable/query';
    final params = [
      const ParameterSpec(
        name: 'limit',
        location: ParameterLocation.query,
        type: 'integer',
        required: false,
        description: 'Max rows to return (default 25)',
      ),
      for (final col in columns.take(6))
        ParameterSpec(
          name: 'filter_${toSnakeCase(col.name)}',
          location: ParameterLocation.query,
          type: col.type,
          required: false,
          description: 'Optional equality filter for column ${col.name}',
        ),
    ];

    return CapabilityOperation(
      id: 'db_query_$snakeTable',
      toolName: 'query_$snakeTable',
      method: 'QUERY',
      path: path,
      summary: 'Read-only parameterized query on "$table" (${columns.length} columns)',
      description:
          'Safe read-only lookup against table "$table" with columns: ${columns.map((c) => c.name).join(', ')}',
      safety: OperationSafety.readOnly,
      enabled: true,
      requiresConfirmation: false,
      source: OperationSource.dbSchema,
      parameters: params,
      sourceFile: sourceFile,
      sourceLine: sourceLine,
      fingerprint: computeOperationFingerprint(
        method: 'QUERY',
        path: path,
        parameters: params,
      ),
      metadata: {
        'table': table,
        'columns': columns.map((c) => {'name': c.name, 'type': c.type}).toList(),
      },
    );
  }

  String _sqlTypeToJsonType(String raw) {
    final upper = raw.toUpperCase();
    if (upper.contains('INT') || upper.contains('SERIAL')) return 'integer';
    if (upper.contains('NUM') || upper.contains('DEC') || upper.contains('FLOAT') || upper.contains('REAL')) {
      return 'number';
    }
    if (upper.contains('BOOL')) return 'boolean';
    return 'string';
  }

  String _prismaTypeToJsonType(String raw) {
    return switch (raw) {
      'Int' || 'BigInt' => 'integer',
      'Float' || 'Decimal' => 'number',
      'Boolean' => 'boolean',
      'Json' => 'object',
      _ => 'string',
    };
  }
}
