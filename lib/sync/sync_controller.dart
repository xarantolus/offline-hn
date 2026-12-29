import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/policy/network_policy.dart';
import 'package:offline_hn/data/policy/run_policy.dart';
import 'package:offline_hn/data/policy/staleness.dart';
import 'package:offline_hn/data/repository/settings_store.dart';
import 'package:offline_hn/data/repository/sync_repository.dart';
import 'package:offline_hn/sync/connection_probe.dart';
import 'package:offline_hn/sync/foreground_marker.dart';
import 'package:offline_hn/sync/live_progress.dart';
import 'package:offline_hn/sync/power_saver.dart';
import 'package:offline_hn/sync/schedule_policy.dart';
import 'package:offline_hn/sync/sync_notifier.dart';
import 'package:offline_hn/sync/work_queue.dart';

enum SyncRequest {
  /// A sync is queued, or the one already waiting or running will serve.
  queued,

  /// Nothing could be fetched over the current connection.
  noConnection,
}

/// Ends the run in progress for good and tells the job running it to stop. The
/// run is recorded first, so the stop cannot be mistaken for the platform
/// taking the job away, which leaves the run to be resumed.
Future<void> stopRunning(
  SyncRepository syncs,
  WorkQueue queue,
  DateTime now,
) async {
  await syncs.abandonOpen(now);
  await queue.cancelSync();
}

/// A refresh takes the place of a full update that was waiting for a charger
/// or Wi-Fi. Called from the refresh's own job, this queues the full update
/// again behind it when one is unfinished or due.
Future<void> queueFullUpdateAfterRefresh(
  SyncRepository syncs,
  SettingsStore settings,
  WorkQueue queue,
  DateTime now,
) async {
  final unfinished = await syncs.unfinishedFullUpdate(now);
  if (unfinished == null && !isStale(await syncs.lastFullUpdate(), now)) return;
  final trigger = unfinished?.trigger ?? SyncTrigger.catchUp;
  await queue.enqueueSync(
    trigger,
    requirementsFor(trigger, await settings.load()),
    existing: ExistingSync.runAfter,
  );
}

/// What the screens use. They never fetch: they ask here, and watch the
/// database through [progress] and [lastSync].
class SyncController {
  SyncController({
    required this._syncs,
    required this._settings,
    required this._probe,
    required this._power,
    required this._queue,
    required this._notifier,
    required this._marker,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final SyncRepository _syncs;
  final SettingsStore _settings;
  final ConnectionProbe _probe;
  final PowerSaver _power;
  final WorkQueue _queue;
  final RunNotifier _notifier;
  final ForegroundMarker _marker;
  final DateTime Function() _clock;

  /// Null when no run is in progress.
  Stream<SyncProgress?> get progress =>
      withoutDeadRuns(_syncs.watchProgress(), _clock);

  Stream<DateTime?> get lastSync => _syncs.watchLastSuccessfulSync();

  /// The connection now, then every change.
  Stream<ConnectionKind> get connection async* {
    yield await _probe.current();
    yield* _probe.changes;
  }

  /// What keeps the catch-up on open from starting now. When anything does,
  /// the empty screen offers the fetch itself.
  Future<Set<AutomaticHold>> automaticHoldsNow() async {
    final settings = await _settings.load();
    return automaticHolds(
      syncAllowance(
        trigger: SyncTrigger.catchUp,
        connection: await _probe.current(),
        settings: settings,
      ),
      settings,
      _clock(),
      batterySaver: await _power.isOn(),
    );
  }

  Future<SyncRequest> requestSync(SyncTrigger trigger) async {
    final settings = await _settings.load();
    final allowance = syncAllowance(
      trigger: trigger,
      connection: await _probe.current(),
      settings: settings,
    );
    if (allowance == SyncAllowance.nothing) return SyncRequest.noConnection;
    await _queue.enqueueSync(
      trigger,
      requirementsFor(trigger, settings),
      existing: trigger.userInitiated && !await _syncs.isExecuting()
          ? ExistingSync.replace
          : ExistingSync.join,
    );
    return SyncRequest.queued;
  }

  /// An empty store counts as stale.
  Future<void> catchUpIfStale() async {
    final now = _clock();
    if (automaticUpdatesPaused(
      await _settings.read(Settings.updatePause),
      now,
    )) {
      return;
    }
    if (await _power.isOn()) return;
    if (isStale(await _syncs.lastFullUpdate(), now)) {
      await requestSync(SyncTrigger.catchUp);
    }
  }

  Future<void> stop() async {
    await stopRunning(_syncs, _queue, _clock());
    await _notifier.appOpened();
  }

  Future<void> appResumed() async {
    await _marker.setForeground(value: true);
    await _notifier.appOpened();
  }

  Future<void> appPaused() async {
    await _marker.setForeground(value: false);
    final running = await _syncs.watchProgress().first;
    if (running != null && runIsAlive(running.heartbeatAt, _clock())) {
      await _notifier.appLeft();
    }
  }
}
