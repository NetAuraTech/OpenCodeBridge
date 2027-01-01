import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:opencodebridge/core/app/app_mode.dart';
import 'package:opencodebridge/core/app/app_providers.dart' hide AppMode;
import 'package:opencodebridge/core/ui/locale.dart';
import 'package:opencodebridge/docker/docker_providers.dart';
import 'package:opencodebridge/docker/docker_repository.dart';
import 'package:opencodebridge/docker/model/compose_project.dart';
import 'package:opencodebridge/docker/model/container.dart';
import 'package:opencodebridge/docker/presentation/compose_section.dart';
import 'package:opencodebridge/docker/presentation/container_detail.dart';
import 'package:opencodebridge/docker/presentation/container_list.dart';
import 'package:opencodebridge/settings/presentation/settings_tab.dart';
import 'package:opencodebridge/settings/settings_providers.dart';
import 'package:opencodebridge/settings/settings_repository.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';
import 'package:opencodebridge/tunnel/presentation/tailscale_setup.dart';
import 'package:opencodebridge/tunnel/tunnel_providers.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDockerRepository extends DockerRepository {
  _FakeDockerRepository() : super(Uri.parse('http://bridge.test/'));

  @override
  Future<List<DockerContainer>> list() async => const [];

  @override
  Stream<String> logs(String name, {bool follow = true}) => Stream.empty();
}

class _FakeTunnelRepository extends TunnelRepository {
  _FakeTunnelRepository(this.reportValue)
    : super(Uri.parse('http://bridge.test/'));

  final TunnelReport reportValue;

  @override
  Future<TunnelReport> report() async => reportValue;
}

Future<SettingsRepository> _frenchSettings() async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsRepository.load();
  settings.locale = AppLocale.french;
  return settings;
}

void main() {
  group('docker/tunnel localizations (issue #786)', () {
    test('states, actions and compose verbs follow the locale', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.dockerState(DockerState.exited), 'exited');
      expect(fr.dockerState(DockerState.exited), 'arrêté');
      expect(en.dockerActionLabel(DockerAction.start), 'Start');
      expect(fr.dockerActionLabel(DockerAction.start), 'Démarrer');
      expect(en.composeActionVerb(ComposeAction.up), 'start');
      expect(fr.composeActionVerb(ComposeAction.up), 'démarrer');
      expect(fr.composeActionLabel(ComposeAction.recreate), 'Recréer');
      expect(en.composeUpCount(1, 2), '1/2 up');
      expect(fr.composeUpCount(1, 2), '1/2 démarrés');
    });

    test('number, percent and byte formatting follow the locale', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.formatPercent(12.5), '12.5%');
      expect(fr.formatPercent(12.5), '12,5 %');
      expect(en.formatPercent(null), 'Unknown');
      expect(fr.formatPercent(null), 'Inconnu');
      expect(en.formatBytes(512), '512 B');
      expect(fr.formatBytes(1536), '1,5 KiB');
      expect(en.formatBytes(null), 'Unknown');
      expect(fr.formatInspectList(const []), 'Aucun');
      expect(en.formatInspectList(const ['a', 'b']), 'a; b');
    });

    test('tunnel status, hint and diagnostics follow the locale', () {
      final en = AppLocalizations(AppLocale.english);
      final fr = AppLocalizations(AppLocale.french);
      expect(en.tunnelStatusLabel(TunnelStatus.connected), 'Tunnel up');
      expect(fr.tunnelStatusLabel(TunnelStatus.connected), 'Tunnel actif');
      expect(
        en.tunnelHint(TunnelStatus.connected, '100.100.100.100'),
        'connected to the tailnet (100.100.100.100)',
      );
      expect(
        fr.tunnelHint(TunnelStatus.connected, '100.100.100.100'),
        'connecté au tailnet (100.100.100.100)',
      );
      expect(
        fr.diagnosticGuidance(TunnelDiagnosticCategory.cliMissing),
        'CLI Tailscale introuvable. Installez Tailscale, puis vérifiez de nouveau.',
      );
      expect(fr.daemonVerb(true), 'démarrer');
      expect(en.daemonVerb(false), 'stop');
    });
  });

  testWidgets('DockerContainerCard renders French state', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DockerContainerCard(
            container: const DockerContainer(
              name: 'web',
              image: 'nginx:latest',
              state: DockerState.exited,
              uptime: null,
            ),
            onTap: () {},
            l10n: const AppLocalizations(AppLocale.french),
          ),
        ),
      ),
    );
    // The state word leads the « state · image » line — the mockup's
    // prefix (the #918 follow-up) — and the state dot carries the wire
    // state on its own key.
    expect(find.text('arrêté · nginx:latest'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('container-state-web-exited')),
      findsOneWidget,
    );
  });

  testWidgets('DockerContainerDetailScreen renders French labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DockerContainerDetailScreen(
          repository: _FakeDockerRepository(),
          container: const DockerContainer(
            name: 'web',
            image: 'nginx:latest',
            state: DockerState.exited,
            uptime: null,
          ),
          l10n: const AppLocalizations(AppLocale.french),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('arrêté'), findsOneWidget);
    expect(find.text('Non démarré'), findsOneWidget);
    expect(find.text('Démarrer'), findsOneWidget);
    expect(find.text('Métriques'), findsOneWidget);
    expect(find.text('Charger les métriques'), findsOneWidget);
    expect(find.text('Journaux'), findsOneWidget);
  });

  testWidgets('DockerComposeSection renders French labels', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final settings = await _frenchSettings();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          dockerProvider.overrideWithValue(_FakeDockerRepository()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DockerComposeSection(
              projects: const [
                ComposeProject(
                  id: 'proj',
                  project: 'proj',
                  path: '/repo',
                  composeFile: '/repo/docker-compose.yml',
                  services: [
                    ComposeService(name: 'web', state: DockerState.running),
                    ComposeService(name: 'db', state: null),
                  ],
                ),
              ],
              loading: false,
              error: null,
              reload: () async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/2 démarrés'), findsOneWidget);
    expect(find.text('Tout démarrer'), findsOneWidget);
    // Volumes et réseaux lives in the More… menu (issue #918's hierarchy).
    await tester.tap(find.byKey(const ValueKey('compose-more-proj')));
    await tester.pumpAndSettle();
    expect(find.text('Volumes et réseaux'), findsOneWidget);
  });

  testWidgets('TunnelSection renders French status', (tester) async {
    final settings = await _frenchSettings();
    final tunnel = _FakeTunnelRepository(
      const TunnelReport(
        status: TunnelStatus.connected,
        magicDnsName: 'test-host.tailnet-test.ts.net.',
        tailnetIp: '100.100.100.100',
        diagnosticCategory: TunnelDiagnosticCategory.cliMissing,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWithValue(settings),
          tunnelProvider.overrideWithValue(tunnel),
          appModeProvider.overrideWithValue(AppModeEntry(mode: AppMode.server)),
          appActionsProvider.overrideWithValue(const AppActionsBag()),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsTab())),
      ),
    );
    await tester.pumpAndSettle();
    // The Tunnel section lives on the Connection Settings tab (issue #804).
    final tab = find.byKey(const ValueKey('settings-tab-connection'));
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.byKey(const ValueKey('tunnel-status')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.byKey(const ValueKey('tunnel-check')),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    // The status is one combined colored line (the mockup).
    expect(
      find.text('Tunnel actif · connecté au tailnet (100.100.100.100)'),
      findsOneWidget,
    );
    expect(
      find.text('MagicDNS : test-host.tailnet-test.ts.net.'),
      findsOneWidget,
    );
    expect(find.text('IP du tailnet : 100.100.100.100'), findsOneWidget);
    expect(find.text('Vérifier maintenant'), findsOneWidget);
    expect(find.text('Arrêter Tailscale'), findsOneWidget);
    expect(find.text('Reconfigurer'), findsOneWidget);
    expect(
      find.text(
        'CLI Tailscale introuvable. Installez Tailscale, puis vérifiez de nouveau.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('TailscaleSetupDialog prompt renders French copy', (
    tester,
  ) async {
    final settings = await _frenchSettings();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appSettingsProvider.overrideWithValue(settings)],
        child: MaterialApp(
          home: Scaffold(
            body: TailscaleSetupDialog(
              flow: TailscaleSetupFlow(
                seams: const TailscaleSetupSeams(),
                repository: _FakeTunnelRepository(
                  const TunnelReport(status: TunnelStatus.notInstalled),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Installer Tailscale ?'), findsOneWidget);
    expect(find.text('Plus tard'), findsOneWidget);
    expect(find.text('Installer'), findsOneWidget);
  });
}
