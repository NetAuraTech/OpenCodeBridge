import 'package:flutter/foundation.dart';

import 'model/orb.dart';
import 'orbs_repository.dart';

/// The phase of the create-orb wizard (spec §9.3): the form, the live boot,
/// the ready card behind the sheet, the failed boot.
enum CreationPhase { form, boot, ready, failed }

/// The create-orb wizard's state (issue #96, spec §9.3), owned at the tab
/// scope (ADR-0011): the bottom sheet renders it, and the create's POST
/// future is tracked against it, so closing the sheet mid-boot keeps the
/// creation alive. The tab-scoped provider holds the in-flight instance;
/// the sheet renders it through a [ListenableBuilder], so the staged boot
/// log updates re-render the sheet alone, not the card grid behind it.
class OrbCreation extends ChangeNotifier {
  CreationPhase phase = CreationPhase.form;

  /// The picked project (id + display label), `null` before the pick.
  String? projectId;
  String? projectLabel;

  /// The orb name being created.
  String name = '';

  /// The staged boot log (the `orb.boot` lines of the new orb), most recent
  /// last, capped.
  List<String> logLines = const [];

  /// The created record, on the ready phase.
  OrbRecord? record;

  /// The create's failure, on the failed phase.
  OrbCreateError? error;

  /// A failure message when the create failed outside the wire contract.
  String? failure;

  void selectProject(String id, String label) {
    projectId = id;
    projectLabel = label;
    notifyListeners();
  }

  void setName(String value) {
    name = value;
    notifyListeners();
  }

  /// The form was submitted: the POST went out, the boot log is streaming.
  void start() {
    phase = CreationPhase.boot;
    notifyListeners();
  }

  /// An `orb.boot` line for the orb being created (the tab filters by the
  /// known-id set at POST time); the log is capped to the newest 400 lines.
  void appendLog(String line) {
    final kept = logLines.length >= 400
        ? logLines.skip(logLines.length - 400)
        : logLines;
    logLines = [...kept, line];
    notifyListeners();
  }

  void ready(OrbRecord created) {
    record = created;
    phase = CreationPhase.ready;
    notifyListeners();
  }

  void failed({OrbCreateError? createError, String? message}) {
    error = createError;
    failure = message;
    phase = CreationPhase.failed;
    notifyListeners();
  }
}
