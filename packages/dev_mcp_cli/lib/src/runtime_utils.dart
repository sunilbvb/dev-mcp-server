import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolves the `dart` CLI executable even when running inside an AOT-compiled binary.
String resolveDartExecutable() {
  final exe = p.basename(Platform.resolvedExecutable).toLowerCase();
  if (exe == 'dart' || exe == 'dart.exe') {
    return Platform.resolvedExecutable;
  }
  return 'dart';
}

/// Opens [url] in the system's default browser across macOS, Linux, and Windows.
Future<void> openUrlInBrowser(String url) async {
  if (Platform.isMacOS) {
    await Process.run('open', [url]);
  } else if (Platform.isLinux) {
    await Process.run('xdg-open', [url]);
  } else if (Platform.isWindows) {
    await Process.run('cmd', ['/c', 'start', '', url]);
  }
}

/// Returns true if [input] looks like a remote Git / GitHub repository URL.
bool isGitRepoUrl(String input) {
  final trimmed = input.trim();
  return trimmed.startsWith('https://github.com/') ||
      trimmed.startsWith('https://gitlab.com/') ||
      trimmed.startsWith('https://bitbucket.org/') ||
      trimmed.startsWith('git@') ||
      (trimmed.startsWith('https://') && trimmed.endsWith('.git'));
}

/// Shallow-clones a remote Git repository into a temporary directory for scanning.
Future<Directory> cloneGitRepo(String url) async {
  final tempDir = Directory.systemTemp.createTempSync('dev_mcp_git_');
  final result = await Process.run(
    'git',
    ['clone', '--depth', '1', url.trim(), tempDir.path],
  );
  if (result.exitCode != 0) {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    throw StateError(
      'git clone failed for $url (exit ${result.exitCode}): ${result.stderr}',
    );
  }
  return tempDir;
}
