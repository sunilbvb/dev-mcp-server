import 'dart:io';

import '../models/capability_report.dart';
import '../models/project_profile.dart';

/// Contract for pluggable stack/capability scanners orchestrated by `ProjectScanner`.
abstract class CapabilityScanner {
  String get id;

  bool supports(ProjectProfile profile);

  List<CapabilityOperation> scan(Directory rootDir, ProjectProfile profile);
}
