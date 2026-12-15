/// A workspace package or sub-project discovered inside a repository (e.g. Melos/npm workspace).
class WorkspacePackage {
  const WorkspacePackage({
    required this.name,
    required this.relativePath,
    required this.stack,
    this.dependencies = const [],
  });

  final String name;
  final String relativePath;
  final String stack;
  final List<String> dependencies;

  Map<String, dynamic> toJson() => {
        'name': name,
        'relativePath': relativePath,
        'stack': stack,
        'dependencies': dependencies,
      };

  factory WorkspacePackage.fromJson(Map<String, dynamic> json) {
    return WorkspacePackage(
      name: json['name'] as String? ?? '',
      relativePath: json['relativePath'] as String? ?? '.',
      stack: json['stack'] as String? ?? 'Unknown',
      dependencies: (json['dependencies'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

/// Configuration, SDK, CLI binary, or file prerequisite inferred from a project's tech stack.
class ConfigRequirement {
  const ConfigRequirement({
    required this.id,
    required this.name,
    required this.category,
    required this.required,
    required this.satisfied,
    required this.details,
    this.sourceFile = '',
  });

  final String id;
  final String name;
  final String category; // toolchain | config | env | architecture
  final bool required;
  final bool satisfied;
  final String details;
  final String sourceFile;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'required': required,
        'satisfied': satisfied,
        'details': details,
        'sourceFile': sourceFile,
      };

  factory ConfigRequirement.fromJson(Map<String, dynamic> json) {
    return ConfigRequirement(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      category: json['category'] as String? ?? 'config',
      required: json['required'] as bool? ?? true,
      satisfied: json['satisfied'] as bool? ?? false,
      details: json['details'] as String? ?? '',
      sourceFile: json['sourceFile'] as String? ?? '',
    );
  }
}

/// Suggested project structure or non-invasive adapter that makes a project MCP-ready.
class StructureSuggestion {
  const StructureSuggestion({
    required this.id,
    required this.title,
    required this.stack,
    required this.description,
    required this.unlocksSummary,
    this.isNonInvasive = false,
    this.recommended = false,
    this.previewPaths = const [],
  });

  final String id;
  final String title;
  final String stack;
  final String description;
  final String unlocksSummary;
  final bool isNonInvasive;
  final bool recommended;
  final List<String> previewPaths;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'stack': stack,
        'description': description,
        'unlocksSummary': unlocksSummary,
        'isNonInvasive': isNonInvasive,
        'recommended': recommended,
        'previewPaths': previewPaths,
      };

  factory StructureSuggestion.fromJson(Map<String, dynamic> json) {
    return StructureSuggestion(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      stack: json['stack'] as String? ?? 'Generic',
      description: json['description'] as String? ?? '',
      unlocksSummary: json['unlocksSummary'] as String? ?? '',
      isNonInvasive: json['isNonInvasive'] as bool? ?? false,
      recommended: json['recommended'] as bool? ?? false,
      previewPaths: (json['previewPaths'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

/// Planned or applied file action during structure scaffolding.
class PlannedStructureFile {
  const PlannedStructureFile({
    required this.relativePath,
    required this.action, // create | skip
    required this.description,
  });

  final String relativePath;
  final String action;
  final String description;

  bool get willCreate => action == 'create';

  Map<String, dynamic> toJson() => {
        'relativePath': relativePath,
        'action': action,
        'description': description,
      };

  factory PlannedStructureFile.fromJson(Map<String, dynamic> json) {
    return PlannedStructureFile(
      relativePath: json['relativePath'] as String? ?? '',
      action: json['action'] as String? ?? 'create',
      description: json['description'] as String? ?? '',
    );
  }
}

/// Stack topology, architecture hints, required configs, and structure suggestions for a project.
class ProjectProfile {
  const ProjectProfile({
    this.detectedStacks = const [],
    this.architectureHints = const [],
    this.packages = const [],
    this.configRequirements = const [],
    this.suggestions = const [],
    this.readinessNotes = const [],
  });

  final List<String> detectedStacks;
  final List<String> architectureHints;
  final List<WorkspacePackage> packages;
  final List<ConfigRequirement> configRequirements;
  final List<StructureSuggestion> suggestions;
  final List<String> readinessNotes;

  bool get hasMissingRequiredConfigs =>
      configRequirements.any((c) => c.required && !c.satisfied);

  ProjectProfile copyWith({
    List<String>? detectedStacks,
    List<String>? architectureHints,
    List<WorkspacePackage>? packages,
    List<ConfigRequirement>? configRequirements,
    List<StructureSuggestion>? suggestions,
    List<String>? readinessNotes,
  }) {
    return ProjectProfile(
      detectedStacks: detectedStacks ?? this.detectedStacks,
      architectureHints: architectureHints ?? this.architectureHints,
      packages: packages ?? this.packages,
      configRequirements: configRequirements ?? this.configRequirements,
      suggestions: suggestions ?? this.suggestions,
      readinessNotes: readinessNotes ?? this.readinessNotes,
    );
  }

  Map<String, dynamic> toJson() => {
        'detectedStacks': detectedStacks,
        'architectureHints': architectureHints,
        'packages': packages.map((p) => p.toJson()).toList(),
        'configRequirements': configRequirements.map((c) => c.toJson()).toList(),
        'suggestions': suggestions.map((s) => s.toJson()).toList(),
        'readinessNotes': readinessNotes,
      };

  factory ProjectProfile.fromJson(Map<String, dynamic> json) {
    return ProjectProfile(
      detectedStacks: (json['detectedStacks'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      architectureHints: (json['architectureHints'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      packages: (json['packages'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => WorkspacePackage.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      configRequirements:
          (json['configRequirements'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (e) => ConfigRequirement.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList(),
      suggestions: (json['suggestions'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (e) => StructureSuggestion.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      readinessNotes: (json['readinessNotes'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}
