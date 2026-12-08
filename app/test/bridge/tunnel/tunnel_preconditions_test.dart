import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_binary.dart';
import 'package:opencodebridge/bridge/tunnel/cloudflared_config.dart';
import 'package:opencodebridge/bridge/tunnel/tunnel_preconditions.dart';
import 'package:opencodebridge/core/host/fake_host_platform_adapter.dart';
import 'package:opencodebridge/tunnel/model/tunnel_report.dart';

/// The cloudflared binary file name for the current host OS: `cloudflared.exe`
/// on Windows (the executable suffix the process identity and the PATH lookup
/// carry), `cloudflared` elsewhere (Linux/macOS). Used by test fixtures that
/// write the binary file for [CloudflaredBinary.ensure] to find.
String get kCloudflaredBinaryName =>
    Platform.isWindows ? 'cloudflared.exe' : 'cloudflared';
const String _kCredentialsUuid = '11111111-2222-3333-4444-555555555555';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opencodebridge-tunnel');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> writeBinary() async {
    await File(joinUnderHome(dir.path, kCloudflaredBinaryName))
        .writeAsString('the binary');
    await File(joinUnderHome(dir.path, 'version'))
        .writeAsString(CloudflaredBinary.pinnedVersion);
  }

  Future<CloudflaredConfigFile> writeConfig({String? source}) async {
    final file = File(joinUnderHome(dir.path, 'cloudflared.yml'));
    await file.writeAsString(
      source ??
          'tunnel: my-tunnel\n'
              'credentials-file: ${dir.path}/$_kCredentialsUuid.json\n'
              'ingress:\n'
              '  - hostname: bridge.example.com\n'
              '    service: http://127.0.0.1:48201\n',
    );
    return CloudflaredConfigFile(file: file);
  }

  Future<void> writeCredentials() async {
    await File(joinUnderHome(dir.path, '$_kCredentialsUuid.json'))
        .writeAsString('{"TunnelID": "$_kCredentialsUuid"}');
  }

  TunnelPreconditionChecker checker({
    required CloudflaredConfigFile configFile,
    Future<bool> Function(String)? dnsResolves,
    Future<AccessVerdict> Function(String)? accessProbe,
  }) {
    return TunnelPreconditionChecker(
      binary: CloudflaredBinary(
        dir: Directory(dir.path),
        resolveArch: () async => 'amd64',
        downloader: (Uri url, File target) async {},
      ),
      configFile: configFile,
      bridgePort: 48201,
      dnsResolves: dnsResolves ?? ((String host) async => true),
      accessProbe:
          accessProbe ?? (String host) async => AccessVerdict.enforcing,
    );
  }

  group('TunnelPreconditionChecker.check', () {
    test('every precondition met: allMet with the parsed config', () async {
      await writeBinary();
      final config = await writeConfig();
      await writeCredentials();
      final check = await checker(configFile: config).check();

      expect(check.allMet, isTrue);
      expect(check.missing, isEmpty);
      expect(check.config?.hostname, 'bridge.example.com');
      expect(check.config?.servicePort, 48201);
    });

    test('the missing config is reported', () async {
      await writeBinary();
      await writeCredentials();
      final config = CloudflaredConfigFile(
        file: File(joinUnderHome(dir.path, 'cloudflared.yml')),
      );
      final check = await checker(configFile: config).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.config]);
      expect(check.missing.first.message, contains('cloudflared.yml'));
    });

    test('the invalid config is reported', () async {
      await writeBinary();
      await writeCredentials();
      final config = await writeConfig(source: 'tunnel: [unclosed\n');
      final check = await checker(configFile: config).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.config]);
    });

    test('a config routing away from the bridge is reported', () async {
      await writeBinary();
      await writeCredentials();
      final config = await writeConfig(
        source:
            'tunnel: my-tunnel\n'
            'credentials-file: ${dir.path}/$_kCredentialsUuid.json\n'
            'ingress:\n'
            '  - hostname: bridge.example.com\n'
            '    service: http://127.0.0.1:9999\n',
      );
      final check = await checker(configFile: config).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.config]);
      expect(check.missing.first.message, contains('9999'));
    });

    test('the missing credentials are reported', () async {
      await writeBinary();
      final config = await writeConfig();
      final check = await checker(configFile: config).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.credentials]);
    });

    test('the binary that cannot be installed is reported', () async {
      final config = await writeConfig();
      await writeCredentials();
      final check = await TunnelPreconditionChecker(
        binary: CloudflaredBinary(
          dir: Directory(dir.path),
          resolveArch: () async => 'amd64',
          downloader: (Uri url, File target) async =>
              throw const SocketException('no network'),
        ),
        configFile: config,
        bridgePort: 48201,
        dnsResolves: (String host) async => true,
        accessProbe: (String host) async => AccessVerdict.enforcing,
      ).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.binary]);
    });

    test('the missing DNS route is reported', () async {
      await writeBinary();
      final config = await writeConfig();
      await writeCredentials();
      final check = await checker(
        configFile: config,
        dnsResolves: (String host) async => false,
      ).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.dnsRoute]);
      expect(check.missing.first.message, contains('bridge.example.com'));
    });

    test('an open tunnel (no Access) is reported', () async {
      await writeBinary();
      final config = await writeConfig();
      await writeCredentials();
      final check = await checker(
        configFile: config,
        accessProbe: (String host) async => AccessVerdict.open,
      ).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.access]);
      expect(check.missing.first.message, contains('open'));
    });

    test('an unreachable hostname is reported', () async {
      await writeBinary();
      final config = await writeConfig();
      await writeCredentials();
      final check = await checker(
        configFile: config,
        accessProbe: (String host) async => AccessVerdict.unreachable,
      ).check();

      expect(check.allMet, isFalse);
      expect(check.missing.map((s) => s.id), [TunnelSetupStep.access]);
    });
  });

  group(
    'TunnelPreconditionChecker on the Windows-shaped adapter (issue #545)',
    () {
      // The preconditions resolve every home-derived path through the
      // host-platform adapter (issue #545): under the fake Windows profile
      // the `~`-shaped credentials-file expands to the profile, and a
      // missing step stays visibly missing with the Windows-shaped path in
      // the report.

      late FakeHostPlatformAdapter adapter;

      setUp(() {
        adapter = FakeHostPlatformAdapter();
      });

      test(
        'a ~ credentials-file resolves under the adapter home and is met',
        () async {
          // The Windows home is a real temp dir on this host (the fake
          // drives the shape; the filesystem stays Linux): the profile-
          // shaped credentials file lives under `<home>/.cloudflared/`,
          // exactly where cloudflared writes it on the host.
          adapter.home = dir.path;
          await Directory(joinUnderHome(dir.path, '.cloudflared')).create();
          await File(
            joinUnderHome(dir.path, '.cloudflared/$_kCredentialsUuid.json'),
          ).writeAsString('{"TunnelID": "$_kCredentialsUuid"}');
          final configFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
          await configFile.writeAsString(
            'tunnel: my-tunnel\n'
            'credentials-file: ~/.cloudflared/$_kCredentialsUuid.json\n'
            'ingress:\n'
            '  - hostname: bridge.example.com\n'
            '    service: http://127.0.0.1:48201\n',
          );
          final binaryDir = Directory(joinUnderHome(dir.path, 'bin'));
          await binaryDir.create();
          await File(joinUnderHome(binaryDir.path, kCloudflaredBinaryName))
              .writeAsString('b');
          await File(joinUnderHome(binaryDir.path, 'version'))
              .writeAsString(CloudflaredBinary.pinnedVersion);
          final check = await TunnelPreconditionChecker(
            binary: CloudflaredBinary(
              dir: binaryDir,
              resolveArch: () async => 'amd64',
              downloader: (Uri url, File target) async {},
              makeExecutable: (String path) async {},
            ),
            configFile: CloudflaredConfigFile(file: configFile),
            bridgePort: 48201,
            host: adapter,
            dnsResolves: (String hostname) async => true,
            accessProbe: (String hostname) async => AccessVerdict.enforcing,
          ).check();

          expect(
            check.missing.map((s) => s.id),
            isEmpty,
            reason:
                'the ~ credentials-file resolved through the adapter home: '
                '${check.missing.map((m) => m.message).join('; ')}',
          );
        },
      );

      test('a ~ credentials-file resolves with the home separator under a '
          'Windows profile', () async {
        // A backslash home (the Windows profile shape) joins the
        // `~`-relative path with backslashes (issue #546): the expanded
        // probe path stays Windows-shaped — no mixed `/` separator — and
        // the credentials under it are met.
        final profile = Directory(joinUnderHome(dir.path, 'winprofile'));
        await profile.create(recursive: true);
        adapter.home = profile.path;
        await Directory('${profile.path}${Platform.pathSeparator}.cloudflared')
            .create(recursive: true);
        await File(
          '${profile.path}${Platform.pathSeparator}.cloudflared'
          '${Platform.pathSeparator}$_kCredentialsUuid.json',
        ).writeAsString('{"TunnelID": "$_kCredentialsUuid"}');
        final configFile = File(joinUnderHome(dir.path, 'cloudflared.yml'));
        await configFile.writeAsString(
          'tunnel: my-tunnel\n'
          'credentials-file: ~/.cloudflared/$_kCredentialsUuid.json\n'
          'ingress:\n'
          '  - hostname: bridge.example.com\n'
          '    service: http://127.0.0.1:48201\n',
        );
        final binaryDir = Directory(joinUnderHome(dir.path, 'bin'));
        await binaryDir.create();
        await File(joinUnderHome(binaryDir.path, kCloudflaredBinaryName))
            .writeAsString('b');
        await File(joinUnderHome(binaryDir.path, 'version'))
            .writeAsString(CloudflaredBinary.pinnedVersion);
        final check = await TunnelPreconditionChecker(
          binary: CloudflaredBinary(
            dir: binaryDir,
            resolveArch: () async => 'amd64',
            downloader: (Uri url, File target) async {},
          ),
          configFile: CloudflaredConfigFile(file: configFile),
          bridgePort: 48201,
          host: adapter,
          dnsResolves: (String hostname) async => true,
          accessProbe: (String hostname) async => AccessVerdict.enforcing,
        ).check();

        expect(
          check.missing.map((s) => s.id),
          isEmpty,
          reason:
              'the ~ credentials-file resolved under the Windows profile '
              'with the home separator: '
              '${check.missing.map((m) => m.message).join('; ')}',
        );
      });

      test('the missing config is reported with the Windows path', () async {
        // The default config lives under the adapter's home: with the fake
        // Windows profile the missing-config message names the profile's
        // config path, and the step is visibly missing.
        adapter.home = dir.path;
        final check = await TunnelPreconditionChecker(
          binary: CloudflaredBinary(
            dir: Directory(dir.path),
            resolveArch: () async => 'amd64',
            downloader: (Uri url, File target) async {},
          ),
          configFile: CloudflaredConfigFile(host: adapter),
          bridgePort: 48201,
          host: adapter,
          dnsResolves: (String hostname) async => true,
          accessProbe: (String hostname) async => AccessVerdict.enforcing,
        ).check();

        expect(check.allMet, isFalse);
        expect(
          check.missing.map((s) => s.id),
          contains(TunnelSetupStep.config),
        );
        expect(
          check.missing.first.message,
          contains(
            joinUnderHome(dir.path, '.config/opencodebridge/cloudflared.yml'),
          ),
          reason: 'the report names the adapter-home config path',
        );
      });
    },
  );

  group('the default access probe', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      await server.close(force: true);
    });

    void respond(int status, {String? location}) {
      server.listen((request) {
        request.response.statusCode = status;
        if (location != null) {
          request.response.headers.set(HttpHeaders.locationHeader, location);
        }
        request.response.close();
      });
    }

    Uri uri() => Uri.parse('http://127.0.0.1:${server.port}/');

    test('a redirect to the Access login is enforcing', () async {
      respond(302, location: '/cdn-cgi/access/login');

      expect(await probeAccess(uri()), AccessVerdict.enforcing);
    });

    test('a challenge answer is enforcing', () async {
      respond(403);

      expect(await probeAccess(uri()), AccessVerdict.enforcing);
    });

    test('a plain answer is open', () async {
      respond(200);

      expect(await probeAccess(uri()), AccessVerdict.open);
    });

    test('a redirect elsewhere is open', () async {
      respond(302, location: '/elsewhere');

      expect(await probeAccess(uri()), AccessVerdict.open);
    });
  });
}
