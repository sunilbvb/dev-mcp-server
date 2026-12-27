import 'dart:convert';

import 'project_profile.dart';

/// Risk classification for a discovered project operation.
enum OperationSafety {
  readOnly,
  write,
  destructive;

  static OperationSafety fromString(String value) {
    return OperationSafety.values.firstWhere(
      (e) => e.name == value,
      orElse: () => OperationSafety.write,
    );
  }

  String get label => switch (this) {
        OperationSafety.readOnly => 'Read-only',
        OperationSafety.write => 'Write',
        OperationSafety.destructive => 'Destructive',
      };
}

/// Scanner source that discovered an operation.
enum OperationSource {
  openApi,
  express,
  fastApi,
  cli,
  dbSchema,
  workspace,
  frameworkRoute,
  rules,
  aiDiscovery,
  manual;

  static OperationSource fromString(String value) {
    return OperationSource.values.firstWhere(
      (e) => e.name == value,
      orElse: () => OperationSource.manual,
    );
  }
}

/// Where an operation parameter is passed.
enum ParameterLocation {
  path,
  query,
  body,
  header;

  static ParameterLocation fromString(String value) {
    return ParameterLocation.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ParameterLocation.query,
    );
  }
}

/// Typed parameter extracted from a route, schema, or model.
class ParameterSpec {
  const ParameterSpec({
    required this.name,
    required this.location,
    this.type = 'string',
    this.required = false,
    this.description = '',
  });

  final String name;
  final ParameterLocation location;
  final String type;
  final bool required;
  final String description;

  ParameterSpec copyWith({
    String? name,
    ParameterLocation? location,
    String? type,
    bool? required,
    String? description,
  }) {
    return ParameterSpec(
      name: name ?? this.name,
      location: location ?? this.location,
      type: type ?? this.type,
      required: required ?? this.required,
      description: description ?? this.description,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'location': location.name,
        'type': type,
        'required': required,
        'description': description,
      };

  factory ParameterSpec.fromJson(Map<String, dynamic> json) {
    return ParameterSpec(
      name: json['name'] as String? ?? '',
      location: ParameterLocation.fromString(
        json['location'] as String? ?? 'query',
      ),
      type: json['type'] as String? ?? 'string',
      required: json['required'] as bool? ?? false,
      description: json['description'] as String? ?? '',
    );
  }
}

/// Single capability discovered in a project before exposure as an MCP tool.
class CapabilityOperation {
  const CapabilityOperation({
    required this.id,
    required this.toolName,
    required this.method,
    required this.path,
    required this.summary,
    required this.description,
    required this.safety,
    required this.enabled,
    required this.requiresConfirmation,
    required this.source,
    this.parameters = const [],
    this.riskReasons = const [],
    this.authHints = const [],
    this.groupId,
    this.sourceFile = '',
    this.sourceLine = 0,
    this.fingerprint = '',
    this.metadata = const {},
  });

  final String id;
  final String toolName;
  final String method;
  final String path;
  final String summary;
  final String description;
  final OperationSafety safety;
  final bool enabled;
  final bool requiresConfirmation;
  final OperationSource source;
  final List<ParameterSpec> parameters;
  final List<String> riskReasons;
  final List<String> authHints;
  final String? groupId;
  final String sourceFile;
  final int sourceLine;
  final String fingerprint;
  final Map<String, dynamic> metadata;

  CapabilityOperation copyWith({
    String? id,
    String? toolName,
    String? method,
    String? path,
    String? summary,
    String? description,
    OperationSafety? safety,
    bool? enabled,
    bool? requiresConfirmation,
    OperationSource? source,
    List<ParameterSpec>? parameters,
    List<String>? riskReasons,
    List<String>? authHints,
    String? groupId,
    String? sourceFile,
    int? sourceLine,
    String? fingerprint,
    Map<String, dynamic>? metadata,
  }) {
    return CapabilityOperation(
      id: id ?? this.id,
      toolName: toolName ?? this.toolName,
      method: method ?? this.method,
      path: path ?? this.path,
      summary: summary ?? this.summary,
      description: description ?? this.description,
      safety: safety ?? this.safety,
      enabled: enabled ?? this.enabled,
      requiresConfirmation: requiresConfirmation ?? this.requiresConfirmation,
      source: source ?? this.source,
      parameters: parameters ?? this.parameters,
      riskReasons: riskReasons ?? this.riskReasons,
      authHints: authHints ?? this.authHints,
      groupId: groupId ?? this.groupId,
      sourceFile: sourceFile ?? this.sourceFile,
      sourceLine: sourceLine ?? this.sourceLine,
      fingerprint: fingerprint ?? this.fingerprint,
      metadata: metadata ?? this.metadata,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'toolName': toolName,
        'method': method,
        'path': path,
        'summary': summary,
        'description': description,
        'safety': safety.name,
        'enabled': enabled,
        'requiresConfirmation': requiresConfirmation,
        'source': source.name,
        'parameters': parameters.map((p) => p.toJson()).toList(),
        'riskReasons': riskReasons,
        'authHints': authHints,
        'groupId': groupId,
        'sourceFile': sourceFile,
        'sourceLine': sourceLine,
        'fingerprint': fingerprint,
        'metadata': metadata,
      };

  factory CapabilityOperation.fromJson(Map<String, dynamic> json) {
    return CapabilityOperation(
      id: json['id'] as String? ?? '',
      toolName: json['toolName'] as String? ?? '',
      method: json['method'] as String? ?? 'GET',
      path: json['path'] as String? ?? '/',
      summary: json['summary'] as String? ?? '',
      description: json['description'] as String? ?? '',
      safety: OperationSafety.fromString(json['safety'] as String? ?? 'write'),
      enabled: json['enabled'] as bool? ?? false,
      requiresConfirmation: json['requiresConfirmation'] as bool? ?? false,
      source: OperationSource.fromString(json['source'] as String? ?? 'manual'),
      parameters: (json['parameters'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ParameterSpec.fromJson)
          .toList(),
      riskReasons: (json['riskReasons'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      authHints: (json['authHints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      groupId: json['groupId'] as String?,
      sourceFile: json['sourceFile'] as String? ?? '',
      sourceLine: json['sourceLine'] as int? ?? 0,
      fingerprint: json['fingerprint'] as String? ?? '',
      metadata: Map<String, dynamic>.from(
        (json['metadata'] as Map?) ?? const {},
      ),
    );
  }
}

/// Task-oriented workflow tool grouping multiple related endpoints.
class ToolGroup {
  const ToolGroup({
    required this.id,
    required this.name,
    required this.description,
    required this.operationIds,
    this.enabled = true,
  });

  final String id;
  final String name;
  final String description;
  final List<String> operationIds;
  final bool enabled;

  ToolGroup copyWith({
    String? id,
    String? name,
    String? description,
    List<String>? operationIds,
    bool? enabled,
  }) {
    return ToolGroup(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      operationIds: operationIds ?? this.operationIds,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'operationIds': operationIds,
        'enabled': enabled,
      };

  factory ToolGroup.fromJson(Map<String, dynamic> json) {
    return ToolGroup(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      operationIds: (json['operationIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      enabled: json['enabled'] as bool? ?? true,
    );
  }
}

/// Environment variable key detected without ever reading or storing its value.
class EnvRequirement {
  const EnvRequirement({
    required this.name,
    required this.sourceFile,
    required this.isSecretLike,
  });

  final String name;
  final String sourceFile;
  final bool isSecretLike;

  Map<String, dynamic> toJson() => {
        'name': name,
        'sourceFile': sourceFile,
        'isSecretLike': isSecretLike,
      };

  factory EnvRequirement.fromJson(Map<String, dynamic> json) {
    return EnvRequirement(
      name: json['name'] as String? ?? '',
      sourceFile: json['sourceFile'] as String? ?? '',
      isSecretLike: json['isSecretLike'] as bool? ?? false,
    );
  }
}

/// Computed counts for quick display in CLI and UI.
class CapabilitySummary {
  const CapabilitySummary({
    required this.total,
    required this.readOnly,
    required this.write,
    required this.destructive,
    required this.enabled,
  });

  final int total;
  final int readOnly;
  final int write;
  final int destructive;
  final int enabled;

  factory CapabilitySummary.fromOperations(
    List<CapabilityOperation> operations,
  ) {
    var readOnly = 0;
    var write = 0;
    var destructive = 0;
    var enabled = 0;
    for (final op in operations) {
      switch (op.safety) {
        case OperationSafety.readOnly:
          readOnly++;
        case OperationSafety.write:
          write++;
        case OperationSafety.destructive:
          destructive++;
      }
      if (op.enabled) enabled++;
    }
    return CapabilitySummary(
      total: operations.length,
      readOnly: readOnly,
      write: write,
      destructive: destructive,
      enabled: enabled,
    );
  }

  String toHeadline() =>
      '$total operations: $readOnly read-only, $write write, $destructive destructive ($enabled enabled)';
}

/// Root report produced by scanning a project and edited before generation.
class CapabilityReport {
  const CapabilityReport({
    required this.schemaVersion,
    required this.projectName,
    required this.projectPath,
    required this.detectedStacks,
    required this.baseUrl,
    required this.scannedAt,
    required this.operations,
    required this.groups,
    required this.envRequirements,
    this.useGroupedTools = false,
    this.useLazyTools = false,
    this.includeDevLoop = false,
    this.authHeaderName = '',
    this.authEnvVar = '',
    this.profile,
  });

  final String schemaVersion;
  final String projectName;
  final String projectPath;
  final List<String> detectedStacks;
  final String baseUrl;
  final DateTime scannedAt;
  final List<CapabilityOperation> operations;
  final List<ToolGroup> groups;
  final List<EnvRequirement> envRequirements;
  final bool useGroupedTools;
  final bool useLazyTools;
  final bool includeDevLoop;
  final String authHeaderName;
  final String authEnvVar;
  final ProjectProfile? profile;

  CapabilitySummary get summary => CapabilitySummary.fromOperations(operations);

  CapabilityReport copyWith({
    String? schemaVersion,
    String? projectName,
    String? projectPath,
    List<String>? detectedStacks,
    String? baseUrl,
    DateTime? scannedAt,
    List<CapabilityOperation>? operations,
    List<ToolGroup>? groups,
    List<EnvRequirement>? envRequirements,
    bool? useGroupedTools,
    bool? useLazyTools,
    bool? includeDevLoop,
    String? authHeaderName,
    String? authEnvVar,
    ProjectProfile? profile,
  }) {
    return CapabilityReport(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      projectName: projectName ?? this.projectName,
      projectPath: projectPath ?? this.projectPath,
      detectedStacks: detectedStacks ?? this.detectedStacks,
      baseUrl: baseUrl ?? this.baseUrl,
      scannedAt: scannedAt ?? this.scannedAt,
      operations: operations ?? this.operations,
      groups: groups ?? this.groups,
      envRequirements: envRequirements ?? this.envRequirements,
      useGroupedTools: useGroupedTools ?? this.useGroupedTools,
      useLazyTools: useLazyTools ?? this.useLazyTools,
      includeDevLoop: includeDevLoop ?? this.includeDevLoop,
      authHeaderName: authHeaderName ?? this.authHeaderName,
      authEnvVar: authEnvVar ?? this.authEnvVar,
      profile: profile ?? this.profile,
    );
  }

  Map<String, dynamic> toJson() {
    final s = summary;
    return {
      'schemaVersion': schemaVersion,
      'projectName': projectName,
      'projectPath': projectPath,
      'detectedStacks': detectedStacks,
      'baseUrl': baseUrl,
      'scannedAt': scannedAt.toUtc().toIso8601String(),
      'useGroupedTools': useGroupedTools,
      'useLazyTools': useLazyTools,
      'includeDevLoop': includeDevLoop,
      'authHeaderName': authHeaderName,
      'authEnvVar': authEnvVar,
      'summary': {
        'total': s.total,
        'readOnly': s.readOnly,
        'write': s.write,
        'destructive': s.destructive,
        'enabled': s.enabled,
      },
      'operations': operations.map((o) => o.toJson()).toList(),
      'groups': groups.map((g) => g.toJson()).toList(),
      'envRequirements': envRequirements.map((e) => e.toJson()).toList(),
      if (profile != null) 'profile': profile!.toJson(),
    };
  }

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory CapabilityReport.fromJson(Map<String, dynamic> json) {
    return CapabilityReport(
      schemaVersion: json['schemaVersion'] as String? ?? '1.0',
      projectName: json['projectName'] as String? ?? 'project',
      projectPath: json['projectPath'] as String? ?? '',
      detectedStacks: (json['detectedStacks'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      baseUrl: json['baseUrl'] as String? ?? 'http://localhost:3000',
      scannedAt: DateTime.tryParse(json['scannedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      useGroupedTools: json['useGroupedTools'] as bool? ?? false,
      useLazyTools: json['useLazyTools'] as bool? ?? false,
      includeDevLoop: json['includeDevLoop'] as bool? ?? false,
      authHeaderName: json['authHeaderName'] as String? ?? '',
      authEnvVar: json['authEnvVar'] as String? ?? '',
      operations: (json['operations'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(CapabilityOperation.fromJson)
          .toList(),
      groups: (json['groups'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ToolGroup.fromJson)
          .toList(),
      envRequirements: (json['envRequirements'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(EnvRequirement.fromJson)
          .toList(),
      profile: json['profile'] is Map
          ? ProjectProfile.fromJson(
              Map<String, dynamic>.from(json['profile'] as Map),
            )
          : null,
    );
  }
}
