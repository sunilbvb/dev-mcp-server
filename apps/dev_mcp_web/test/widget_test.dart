import 'package:dev_mcp_core/models.dart';
import 'package:dev_mcp_web/main.dart';
import 'package:dev_mcp_web/widgets/capability_report_tab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('DevMcpStudioApp renders capability studio shell', (tester) async {
    await tester.pumpWidget(const DevMcpStudioApp());
    expect(find.text('dev-mcp-server'), findsOneWidget);
    expect(find.text('1. Capability Report'), findsOneWidget);
    expect(find.text('4. Inspector & Chat'), findsOneWidget);
  });

  testWidgets('CapabilityReportTab displays required configs and suggested structures', (tester) async {
    StructureSuggestion? tapped;
    final report = CapabilityReport(
      schemaVersion: '1.0',
      projectName: 'flutter_demo',
      projectPath: '/tmp/flutter_demo',
      detectedStacks: const ['Dart', 'Flutter'],
      baseUrl: 'http://localhost:3000',
      scannedAt: DateTime.utc(2026, 12, 10),
      operations: const [],
      groups: const [],
      envRequirements: const [],
      profile: const ProjectProfile(
        detectedStacks: ['Dart', 'Flutter'],
        configRequirements: [
          ConfigRequirement(
            id: 'toolchain_flutter',
            name: 'Flutter SDK',
            category: 'toolchain',
            required: true,
            satisfied: true,
            details: 'Required for Flutter tooling',
          ),
        ],
        readinessNotes: ['Adopt Melos or Feature-First to unlock richer MCP tools.'],
        suggestions: [
          StructureSuggestion(
            id: 'flutter-melos-monorepo',
            title: 'Melos Monorepo Architecture',
            stack: 'Flutter / Melos',
            description: 'Organizes apps/ and packages/ with melos.yaml.',
            unlocksSummary: 'Unlocks melos scripts and per-package test tools.',
            recommended: true,
            previewPaths: ['melos.yaml', 'packages/'],
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapabilityReportTab(
            report: report,
            onReportChanged: (_) {},
            onScaffoldSuggestion: (s) async {
              tapped = s;
            },
          ),
        ),
      ),
    );

    expect(find.text('Tech Stack, Workspace & Required Configurations'), findsOneWidget);
    expect(find.text('Suggested MCP-Ready Structures & Non-Invasive Adapters'), findsOneWidget);
    expect(find.text('Melos Monorepo Architecture'), findsOneWidget);

    await tester.tap(find.text('Preview & Create'));
    await tester.pump();
    expect(tapped?.id, equals('flutter-melos-monorepo'));
  });
}
