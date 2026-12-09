import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/net/client_pool.dart';

import '../../support/proxy_policy_spy.dart';

void main() {
  group('ClientPool', () {
    test('one kept-open client per base URL (same client, not a clone)', () {
      final pool = ClientPool();
      final a = Uri.parse('http://127.0.0.1:48201/');
      final b = Uri.parse('http://127.0.0.1:48201/api/sessions');
      final other = Uri.parse('http://127.0.0.1:48202/');
      final tls = Uri.parse('https://127.0.0.1:48201/');

      expect(pool.forBase(a), same(pool.forBase(a)));
      // The base's path/query is not part of the pool key: the same bridge
      // (scheme + host + port) shares one client across its endpoints.
      expect(pool.forBase(a), same(pool.forBase(b)));
      // A different port or scheme is a different bridge: its own client.
      expect(pool.forBase(a), isNot(same(pool.forBase(other))));
      expect(pool.forBase(a), isNot(same(pool.forBase(tls))));
    });
  });

  group('sharedClientPool', () {
    test('serves one client per base (the app-wide shared plumbing)', () {
      expect(sharedClientPool, isA<ClientPool>());
      final base = Uri.parse('http://127.0.0.1:48301/');
      expect(sharedClientPool.forBase(base), isA<HttpClient>());
      expect(
        sharedClientPool.forBase(base),
        same(sharedClientPool.forBase(base)),
      );
    });
  });

  // Issue #577: loopback bridge traffic must bypass the proxy. Dart's
  // HttpClient follows HTTP_PROXY/http_proxy by default — including for
  // 127.0.0.1, which is exempted only via NO_PROXY, and nothing in the app
  // sets a proxy policy — so a dead proxy env var would hijack (and break)
  // every server-mode bridge call. The repro was confirmed on Linux: a
  // bare client with http_proxy pointed at a dead address fails to reach a
  // live loopback server, and a proxy that does answer sees the loopback
  // request in absolute form.
  group('loopback proxy policy (issue #577)', () {
    test('isLoopbackBridgeBase: localhost, 127/8, and ::1 are loopback', () {
      expect(
        isLoopbackBridgeBase(Uri.parse('http://127.0.0.1:48201/')),
        isTrue,
      );
      expect(
        isLoopbackBridgeBase(Uri.parse('http://127.9.8.7:48201/')),
        isTrue,
        reason: 'the whole 127.0.0.0/8 is loopback',
      );
      expect(
        isLoopbackBridgeBase(Uri.parse('http://localhost:48201/')),
        isTrue,
      );
      expect(isLoopbackBridgeBase(Uri.parse('http://[::1]:48201/')), isTrue);
      // Client mode and LAN addresses are not loopback.
      expect(
        isLoopbackBridgeBase(Uri.parse('https://tunnel.example.com/')),
        isFalse,
      );
      expect(
        isLoopbackBridgeBase(Uri.parse('http://10.0.0.5:48201/')),
        isFalse,
      );
      expect(
        isLoopbackBridgeBase(Uri.parse('http://192.168.1.5:48201/')),
        isFalse,
      );
      expect(
        isLoopbackBridgeBase(Uri.parse('http://128.0.0.1:48201/')),
        isFalse,
      );
    });

    test('a loopback base\'s pooled client carries the DIRECT policy', () {
      // HttpClient.findProxy is write-only, so the pool's assignment is
      // observed through the spy (no real proxy env involved).
      final spy = ProxyPolicySpy();
      HttpOverrides.runZoned(
        () => ClientPool().forBase(Uri.parse('http://127.0.0.1:48201/')),
        createHttpClient: (_) => spy,
      );
      expect(
        spy.policyFor(Uri.parse('http://127.0.0.1:48201/api/health')),
        'DIRECT',
      );
    });

    test('every loopback spelling gets DIRECT through the pool', () {
      for (final host in ['127.0.0.1', '127.9.8.7', 'localhost', '[::1]']) {
        final spy = ProxyPolicySpy();
        final base = Uri.parse('http://$host:48201/');
        HttpOverrides.runZoned(
          () => ClientPool().forBase(base),
          createHttpClient: (_) => spy,
        );
        expect(spy.policyFor(base), 'DIRECT', reason: 'host $host');
      }
    });

    test('a non-loopback (tunnel) base keeps the default proxy behavior', () {
      // The client-mode guarantee: no policy is assigned, so the client
      // keeps its default, environment-driven proxy behavior.
      final spy = ProxyPolicySpy();
      HttpOverrides.runZoned(
        () => ClientPool().forBase(Uri.parse('https://tunnel.example.com/')),
        createHttpClient: (_) => spy,
      );
      expect(
        spy.assignedPolicy,
        isNull,
        reason: 'client mode must keep the env-driven proxy behavior',
      );
    });

    test(
      'a loopback pooled client still reaches a live local bridge',
      () async {
        // The policy must not break the happy path: the pooled client talks
        // to a real loopback server.
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..write('ok');
          await req.response.close();
        });
        final base = Uri.parse('http://127.0.0.1:${server.port}/');
        final client = ClientPool().forBase(base);
        final request = await client.getUrl(base.replace(path: 'api/health'));
        final response = await request.close();
        expect(response.statusCode, HttpStatus.ok);
        await response.drain<void>();
      },
    );
  });
}
