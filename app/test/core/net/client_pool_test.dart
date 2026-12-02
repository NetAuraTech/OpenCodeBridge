import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/core/net/client_pool.dart';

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
}
