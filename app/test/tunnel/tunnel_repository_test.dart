import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/tunnel/tunnel_repository.dart';

void main() {
  group('TunnelRepository', () {
    late HttpServer server;
    late Uri base;
    late TunnelRepository client;
    late Map<String, Object?> reportBody;
    late List<String> paths;
    late List<String> bodies;

    /// When set, the server answers every tunnel path with 404 and this
    /// error body.
    late Object? notFound;

    setUp(() async {
      paths = [];
      bodies = [];
      notFound = null;
      reportBody = {
        'status': 'connected',
        'magic_dns_name': 'test-host.tailnet-test.ts.net.',
        'tailnet_ip': '100.100.100.100',
      };
      server = await HttpServer.bind('127.0.0.1', 0);
      base = Uri.parse('http://127.0.0.1:${server.port}');
      client = TunnelRepository(base);
      server.listen((request) async {
        final response = request.response;
        bodies.add(await utf8.decodeStream(request));
        paths.add('${request.method} ${request.uri.path}');
        response.headers.contentType = ContentType.json;
        final error = notFound;
        if (error is Object) {
          response.statusCode = HttpStatus.notFound;
          response.write(jsonEncode(error));
        } else {
          response.statusCode = HttpStatus.ok;
          response.write(jsonEncode(reportBody));
        }
        await response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('report() GETs the tunnel status', () async {
      final report = await client.report();

      expect(paths, ['GET /api/tunnel']);
      // The Tailscale lifecycle shape (ADR-0014, #654): the state plus the
      // serve-URL raw material when connected.
      expect(report.status.name, 'connected');
      expect(report.magicDnsName, 'test-host.tailnet-test.ts.net.');
      expect(report.tailnetIp, '100.100.100.100');
    });

    test('daemonStart() POSTs the daemon start (ADR-0014, #656)', () async {
      final report = await client.daemonStart();

      expect(paths, ['POST /api/tunnel/daemon/start']);
      expect(report.tailnetIp, '100.100.100.100');
    });

    test('daemonStop() POSTs the daemon stop (ADR-0014, #656)', () async {
      final report = await client.daemonStop();

      expect(paths, ['POST /api/tunnel/daemon/stop']);
      expect(report.tailnetIp, '100.100.100.100');
    });

    test(
      'configureServe() POSTs the serve configuration (ADR-0014, #655)',
      () async {
        final report = await client.configureServe();

        expect(paths, ['POST /api/tunnel/serve']);
        expect(report.tailnetIp, '100.100.100.100');
      },
    );

    test('resetServe() POSTs the serve reset (ADR-0014, #655)', () async {
      final report = await client.resetServe();

      expect(paths, ['POST /api/tunnel/serve/reset']);
      expect(report.tailnetIp, '100.100.100.100');
    });

    test(
      'a non-200 answer is a TunnelRepositoryError with the bridge status',
      () async {
        notFound = {'error': 'tunnel_not_configured'};

        try {
          await client.daemonStart();
          fail('expected a TunnelRepositoryError');
        } on TunnelRepositoryError catch (e) {
          expect(e.statusCode, 404);
        }
      },
    );

    test(
      'an unreachable bridge is a TunnelRepositoryError with status 0',
      () async {
        final port = server.port;
        await server.close(force: true);

        try {
          await client.report();
          fail('expected a TunnelRepositoryError');
        } on TunnelRepositoryError catch (e) {
          expect(e.statusCode, 0);
        }
        expect(port, isNonZero);
      },
    );
  });
}
