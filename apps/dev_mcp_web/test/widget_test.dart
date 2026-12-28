import 'package:dev_mcp_core/models.dart';
import 'package:dev_mcp_web/main.dart';
import 'package:dev_mcp_web/services/api_client.dart';
import 'package:dev_mcp_web/widgets/capability_report_tab.dart';
import 'package:dev_mcp_web/widgets/generate_export_tab.dart';
import 'package:dev_mcp_web/widgets/inspector_chat_tab.dart';
import 'package:dev_mcp_web/widgets/workflow_groups_tab.dart';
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

  testWidgets('GenerateExportTab displays Audit MCP button, AGENTS.md, and Meta-MCP configs', (tester) async {
    final report = CapabilityReport(
      schemaVersion: '1.0',
      projectName: 'custom_demo',
      projectPath: '/tmp/custom_demo',
      detectedStacks: const ['Lua', 'Generic Codebase'],
      baseUrl: 'http://localhost:3000',
      scannedAt: DateTime.utc(2026, 12, 20),
      operations: const [],
      groups: const [],
      envRequirements: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GenerateExportTab(
            api: DevMcpApiClient(baseUrl: 'http://127.0.0.1:4173'),
            report: report,
            outputDir: '/tmp/custom_demo/.dev-mcp',
            clientConfigs: const {'cursor_mcp.json': '{}'},
            metaMcpConfigs: const {'meta_mcp_cursor_claude.json': '{"mcpServers":{}}'},
            agentsGuide: '# AI Agent Guide — custom_demo MCP Server',
            onReportChanged: (_) {},
            onStateUpdated: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Audit MCP'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('AGENTS.md'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('AGENTS.md'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('meta_mcp_cursor_claude.json'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('meta_mcp_cursor_claude.json'), findsOneWidget);
  });

  testWidgets('WorkflowGroupsTab & InspectorChatTab expose Lazy, Dev-Loop, Activity, and Eval controls', (tester) async {
    final report = CapabilityReport(
      schemaVersion: '1.0',
      projectName: 'eval_demo',
      projectPath: '/tmp/eval_demo',
      detectedStacks: const ['Node.js'],
      baseUrl: 'http://localhost:3000',
      scannedAt: DateTime.utc(2026, 12, 27),
      operations: const [],
      groups: const [],
      envRequirements: const [],
    );

    CapabilityReport? updated;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkflowGroupsTab(
            report: report,
            onReportChanged: (r) => updated = r,
          ),
        ),
      ),
    );

    expect(find.text('Lazy Tool Discovery Mode (--lazy-tools)'), findsOneWidget);
    expect(find.text('Coding-Agent Dev-Loop Profile (--profile coding-agent)'), findsOneWidget);
    await tester.tap(find.text('Lazy Tool Discovery Mode (--lazy-tools)'));
    await tester.pump();
    expect(updated?.useLazyTools, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InspectorChatTab(
            api: DevMcpApiClient(baseUrl: 'http://127.0.0.1:4173'),
            report: report,
            outputDir: '/tmp/eval_demo/.dev-mcp',
            bridgeRunning: false,
            onBridgeChanged: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Activity (0)'), findsOneWidget);
    expect(find.text('Run Evals'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GenerateExportTab(
            api: DevMcpApiClient(baseUrl: 'http://127.0.0.1:4173'),
            report: report,
            outputDir: '/tmp/eval_demo/.dev-mcp',
            clientConfigs: const {'cursor_mcp.json': '{}'},
            onReportChanged: (_) {},
            onStateUpdated: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Export OpenAPI'), findsOneWidget);
    expect(find.text('Link Cursor'), findsOneWidget);
    expect(find.text('Link Antigravity'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CapabilityReportTab(
            report: report,
            onReportChanged: (_) {},
            onAddCustomRule: () async {},
          ),
        ),
      ),
    );
    expect(find.text('+ Custom Rule / Handler'), findsOneWidget);
  });
}
