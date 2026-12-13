// The notify domain's push-title resolution (spec #617 finding F5, issue
// #623): the push body's session label — the light identity read the
// composition root's default notify construction used to carry as a local
// closure. These tests drive the module with a fake sessions contract.
import 'package:flutter_test/flutter_test.dart';
import 'package:opencodebridge/bridge/core/opencode/opencode_service.dart';
import 'package:opencodebridge/bridge/notify/push_title_resolution.dart';
import 'package:opencodebridge/bridge/sessions/sessions_repository_contract.dart';
import 'package:opencodebridge/sessions/model/session.dart';
import 'package:opencodebridge/sessions/model/session_detail.dart';

/// The scripted sessions contract: only the [OpencodeService] seam
/// ([SessionsRepositoryContract.service]) is reached, through `probe`.
class _FakeBackend implements SessionsRepositoryContract {
  _FakeBackend(this._service);

  final OpencodeService _service;

  @override
  OpencodeService get service => _service;

  @override
  Future<List<Session>> list() async => const [];

  @override
  Future<SessionDetail> detailWithActive(String id) async =>
      throw UnimplementedError('not reached');
}

/// The scripted opencode service seam: `probe` answers the scripted session
/// or throws the scripted error.
class _FakeOpencode extends OpencodeService {
  OpencodeSession probeResult = const OpencodeSession(
    id: 'ses_1',
    title: 'the title',
    projectId: 'p1',
    created: 0,
    location: '/proj/one',
  );
  Object? probeError;
  final List<String> probed = [];

  @override
  Future<OpencodeSession> probe(String id) async {
    probed.add(id);
    final error = probeError;
    if (error != null) throw error;
    return probeResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('pushSessionLabel', () {
    test(
      'resolves the id to the session title (the light identity read)',
      () async {
        final service = _FakeOpencode();

        final label = await pushSessionLabel(
          () => _FakeBackend(service),
          'ses_1',
        );

        expect(label, 'the title');
        expect(service.probed, ['ses_1']);
      },
    );

    test('an empty title degrades to the id', () async {
      final service = _FakeOpencode()
        ..probeResult = const OpencodeSession(
          id: 'ses_1',
          title: '',
          projectId: 'p1',
          created: 0,
          location: '/proj/one',
        );

      expect(
        await pushSessionLabel(() => _FakeBackend(service), 'ses_1'),
        'ses_1',
      );
    });

    test('a gone session (404) degrades to the id', () async {
      final service = _FakeOpencode()
        ..probeError = const OpencodeServiceError(404, 'no such session');

      expect(
        await pushSessionLabel(() => _FakeBackend(service), 'ses_1'),
        'ses_1',
      );
    });

    test('an unreachable service degrades to the id', () async {
      final service = _FakeOpencode()
        ..probeError = const OpencodeServiceError(502, 'down');

      expect(
        await pushSessionLabel(() => _FakeBackend(service), 'ses_1'),
        'ses_1',
      );
    });

    test(
      'no backend (no shared opencode service) degrades to the id',
      () async {
        final service = _FakeOpencode();

        expect(await pushSessionLabel(() => null, 'ses_1'), 'ses_1');
        expect(service.probed, isEmpty, reason: 'no read without a backend');
      },
    );
  });

  group('pushTitleResolver (the PushDispatcher.sessionLabel seam)', () {
    test('hands the dispatcher the same resolution', () async {
      final service = _FakeOpencode();
      final label = pushTitleResolver(() => _FakeBackend(service));

      expect(await label('ses_1'), 'the title');
    });

    test(
      'the backend getter is read per call (the notify-reload shape)',
      () async {
        final service = _FakeOpencode();
        SessionsRepositoryContract? backend;
        final label = pushTitleResolver(() => backend);

        expect(await label('ses_1'), 'ses_1', reason: 'no backend yet');
        backend = _FakeBackend(service);
        expect(
          await label('ses_1'),
          'the title',
          reason: 'the reload re-pointed it',
        );
      },
    );
  });
}
