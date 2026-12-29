import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/model/update_pause.dart';
import 'package:offline_hn/data/repository/settings_store.dart';
import 'package:offline_hn/data/repository/sync_repository.dart';
import 'package:offline_hn/sync/connection_probe.dart';
import 'package:offline_hn/sync/foreground_marker.dart';
import 'package:offline_hn/sync/live_progress.dart';
import 'package:offline_hn/sync/schedule_policy.dart';
import 'package:offline_hn/sync/sync_controller.dart';
import 'package:offline_hn/sync/work_queue.dart';

import 'fakes.dart';

void main() {
  late AppDatabase db;
  late FakeQueue queue;
  late FakeProbe probe;
  late FakePower power;
  late FakeNotifier notifier;
  late SettingsStore settings;
  late SyncRepository syncs;
  late ForegroundMarker marker;
  late SyncController controller;
  var now = DateTime.utc(2026, 10, 10, 12);

  setUp(() {
    now = DateTime.utc(2026, 10, 10, 12);
    db = AppDatabase(NativeDatabase.memory());
    queue = FakeQueue();
    probe = FakeProbe();
    power = FakePower();
    notifier = FakeNotifier();
    settings = SettingsStore(db);
    syncs = SyncRepository(db);
    marker = ForegroundMarker(
      File('${Directory.systemTemp.createTempSync('marker').path}/foreground'),
      currentPid: 42,
    );
    controller = SyncController(
      syncs: syncs,
      settings: settings,
      probe: probe,
      power: power,
      queue: queue,
      notifier: notifier,
      marker: marker,
      clock: () => now,
    );
  });
  tearDown(() => db.close());

  Future<void> finishedSync(DateTime at) async {
    final run = await syncs.beginOrResume(SyncTrigger.manual, at);
    await syncs.finish(run.id, SyncOutcome.succeeded, at);
  }

  group('requesting a sync', () {
    test('enqueues it with the network the trigger needs', () async {
      expect(
        await controller.requestSync(SyncTrigger.manual),
        SyncRequest.queued,
      );
      expect(queue.syncs.single.$1, SyncTrigger.manual);
      expect(queue.syncs.single.$2.network, NetworkRequirement.connected);
    });

    test(
      'a manual sync on mobile data with Wi-Fi only is still queued for text',
      () async {
        probe.kind = ConnectionKind.mobile;
        expect(
          await controller.requestSync(SyncTrigger.manual),
          SyncRequest.queued,
        );
      },
    );

    test(
      'an automatic trigger on mobile data with Wi-Fi only is not',
      () async {
        probe.kind = ConnectionKind.mobile;
        expect(
          await controller.requestSync(SyncTrigger.catchUp),
          SyncRequest.noConnection,
        );
        expect(queue.syncs, isEmpty);
      },
    );

    test('nothing is queued offline', () async {
      probe.kind = ConnectionKind.none;
      expect(
        await controller.requestSync(SyncTrigger.manual),
        SyncRequest.noConnection,
      );
      expect(queue.syncs, isEmpty);
    });

    test('allowing mobile data lets the catch-up through', () async {
      probe.kind = ConnectionKind.mobile;
      await settings.set(Settings.wifiOnly, false);
      expect(
        await controller.requestSync(SyncTrigger.catchUp),
        SyncRequest.queued,
      );
      expect(queue.syncs.single.$2.network, NetworkRequirement.connected);
    });
  });

  group('after a refresh', () {
    Future<void> refreshed() async {
      final run = await syncs.beginOrResume(SyncTrigger.refresh, now);
      await syncs.finish(run.id, SyncOutcome.succeeded, now);
      await queueFullUpdateAfterRefresh(syncs, settings, queue, now);
    }

    test('an unfinished full update is queued to go on as it was', () async {
      final open = await syncs.beginOrResume(SyncTrigger.manual, now);
      await refreshed();
      expect(queue.syncs.single.$1, SyncTrigger.manual);
      expect(queue.syncs.single.$2.charging, isFalse);
      expect(queue.existing.single, ExistingSync.runAfter);
      expect((await syncs.beginOrResume(SyncTrigger.manual, now)).id, open.id);
    });

    test('a full update that is due is queued with its conditions', () async {
      await finishedSync(now.subtract(const Duration(hours: 5)));
      await refreshed();
      expect(queue.syncs.single.$1, SyncTrigger.catchUp);
      expect(queue.syncs.single.$2.charging, isTrue);
    });

    test('nothing is queued soon after a full update', () async {
      await finishedSync(now.subtract(const Duration(minutes: 20)));
      await refreshed();
      expect(queue.syncs, isEmpty);
    });

    test('opening the app still catches up on pages', () async {
      final run = await syncs.beginOrResume(SyncTrigger.refresh, now);
      await syncs.finish(run.id, SyncOutcome.succeeded, now);
      await controller.catchUpIfStale();
      expect(queue.syncs.single.$1, SyncTrigger.catchUp);
    });

    test('stopping it leaves nothing to go on with', () async {
      await syncs.beginOrResume(SyncTrigger.manual, now);
      await syncs.beginOrResume(SyncTrigger.refresh, now);
      await syncs.abandonOpen(now);
      expect(await syncs.unfinishedFullUpdate(now), isNull);
    });
  });

  group('charging', () {
    test(
      'an automatic trigger waits for a charger, a manual one not',
      () async {
        await finishedSync(DateTime.utc(2000));
        await controller.requestSync(SyncTrigger.catchUp);
        await controller.requestSync(SyncTrigger.manual);
        expect(queue.syncs.map((s) => s.$2.charging), [true, false]);
      },
    );

    test('the first update on an empty store waits for a charger', () async {
      await controller.catchUpIfStale();
      expect(queue.syncs.single.$2.charging, isTrue);
    });

    test(
      'a user request replaces a waiting job, but joins a running one',
      () async {
        await controller.requestSync(SyncTrigger.refresh);
        await controller.requestSync(SyncTrigger.catchUp);
        expect(queue.existing, [ExistingSync.replace, ExistingSync.join]);

        final run = await syncs.beginOrResume(
          SyncTrigger.catchUp,
          DateTime.now(),
        );
        await syncs.setExecuting(run.id, value: true);
        await controller.requestSync(SyncTrigger.refresh);
        expect(queue.existing.last, ExistingSync.join);
      },
    );
  });

  group('whether the empty screen must offer the fetch', () {
    test('by default the catch-up waits for a charger', () async {
      expect(await controller.automaticHoldsNow(), {AutomaticHold.charger});
    });

    test('Wi-Fi without the charging rule lets it run by itself', () async {
      await settings.set(Settings.chargingOnly, false);
      expect(await controller.automaticHoldsNow(), isEmpty);
    });

    test('mobile data with Wi-Fi only waits for Wi-Fi', () async {
      await settings.set(Settings.chargingOnly, false);
      probe.kind = ConnectionKind.mobile;
      expect(await controller.automaticHoldsNow(), {AutomaticHold.connection});
      await settings.set(Settings.wifiOnly, false);
      expect(await controller.automaticHoldsNow(), isEmpty);
    });

    test('offline with the charging rule waits for both', () async {
      probe.kind = ConnectionKind.none;
      expect(await controller.automaticHoldsNow(), {
        AutomaticHold.connection,
        AutomaticHold.charger,
      });
    });

    test('the connection stream starts with where things stand', () async {
      probe.kind = ConnectionKind.mobile;
      expect(await controller.connection.first, ConnectionKind.mobile);
    });
  });

  group('catching up on open', () {
    test('an empty store counts as stale', () async {
      await controller.catchUpIfStale();
      expect(queue.syncs.single.$1, SyncTrigger.catchUp);
    });

    test('nothing is queued while automatic updates are paused', () async {
      await settings.set(
        Settings.updatePause,
        const UpdatePause.indefinitely(),
      );
      await controller.catchUpIfStale();
      expect(queue.syncs, isEmpty);
      expect(
        await controller.automaticHoldsNow(),
        contains(AutomaticHold.paused),
      );
    });

    test('nothing is queued while battery saver is on', () async {
      power.on = true;
      await controller.catchUpIfStale();
      expect(queue.syncs, isEmpty);
      expect(
        await controller.automaticHoldsNow(),
        contains(AutomaticHold.batterySaver),
      );
    });

    test('data from the last two hours is left alone', () async {
      await finishedSync(now.subtract(const Duration(minutes: 90)));
      await controller.catchUpIfStale();
      expect(queue.syncs, isEmpty);
    });

    test('older data triggers one', () async {
      await finishedSync(now.subtract(const Duration(hours: 3)));
      await controller.catchUpIfStale();
      expect(queue.syncs, hasLength(1));
    });

    test('a last sync in the future is not trusted', () async {
      await finishedSync(now.add(const Duration(days: 1)));
      await controller.catchUpIfStale();
      expect(queue.syncs, hasLength(1));
    });
  });

  group('leaving and returning', () {
    test(
      'opening the app clears the notification and marks it on screen',
      () async {
        await controller.appResumed();
        expect(notifier.events, ['opened']);
        expect(marker.isForeground, isTrue);
      },
    );

    test('leaving during a run shows the notification', () async {
      final run = await syncs.beginOrResume(SyncTrigger.manual, now);
      await syncs.setPhase(run.id, SyncPhase.comments, now);
      await controller.appResumed();
      await controller.appPaused();
      expect(notifier.events, ['opened', 'left']);
      expect(marker.isForeground, isFalse);
    });

    test('leaving with nothing running shows nothing', () async {
      await controller.appPaused();
      expect(notifier.events, isEmpty);
    });

    test('leaving during a run whose process died shows nothing', () async {
      await syncs.beginOrResume(SyncTrigger.manual, now);
      now = now.add(const Duration(minutes: 30));
      await controller.appPaused();
      expect(notifier.events, isEmpty);
    });
  });

  group('foreground marker', () {
    test('a marker left by another process is not believed', () async {
      final file = File(
        '${Directory.systemTemp.createTempSync('marker').path}/foreground',
      );
      await ForegroundMarker(file, currentPid: 1).setForeground(value: true);
      expect(ForegroundMarker(file, currentPid: 1).isForeground, isTrue);
      expect(ForegroundMarker(file, currentPid: 2).isForeground, isFalse);
    });

    test('no file means in the background', () {
      expect(
        ForegroundMarker(
          File('/nonexistent/foreground'),
          currentPid: 1,
        ).isForeground,
        isFalse,
      );
    });
  });

  group('progress', () {
    test('a run that stops reporting disappears from the stream', () {
      fakeAsync((async) {
        var clock = DateTime.utc(2026, 10, 10, 5);
        final source = StreamController<SyncProgress?>();
        final seen = <bool>[];
        withoutDeadRuns(
          source.stream,
          () => clock,
        ).listen((progress) => seen.add(progress != null));

        source.add(
          SyncProgress(
            runId: 1,
            trigger: SyncTrigger.manual,
            phase: SyncPhase.comments,
            commentsTotal: 10,
            commentsDone: 2,
            heartbeatAt: clock,
          ),
        );
        async.flushMicrotasks();
        expect(seen, [true]);

        clock = clock.add(const Duration(minutes: 2));
        async.elapse(const Duration(minutes: 2));
        expect(seen, [true]);

        clock = clock.add(const Duration(minutes: 3));
        async.elapse(const Duration(minutes: 3));
        expect(seen, [true, false]);
      });
    });

    test('a run that finishes ends the stream value at once', () {
      fakeAsync((async) {
        final source = StreamController<SyncProgress?>();
        final seen = <bool>[];
        withoutDeadRuns(
          source.stream,
          DateTime.now,
        ).listen((progress) => seen.add(progress != null));
        source.add(
          SyncProgress(
            runId: 1,
            trigger: SyncTrigger.manual,
            phase: SyncPhase.pages,
            pagesTotal: 1,
            heartbeatAt: DateTime.now(),
          ),
        );
        source.add(null);
        async.flushMicrotasks();
        expect(seen, [true, false]);
      });
    });
  });

  group('connection kind', () {
    test('Wi-Fi and ethernet are not metered', () {
      expect(connectionKindOf([ConnectivityResult.wifi]), ConnectionKind.wifi);
      expect(
        connectionKindOf([ConnectivityResult.ethernet]),
        ConnectionKind.wifi,
      );
    });

    test('Wi-Fi wins over a mobile link that is also up', () {
      expect(
        connectionKindOf([ConnectivityResult.mobile, ConnectivityResult.wifi]),
        ConnectionKind.wifi,
      );
    });

    test('mobile and VPN-only count as metered, nothing as offline', () {
      expect(
        connectionKindOf([ConnectivityResult.mobile]),
        ConnectionKind.mobile,
      );
      expect(connectionKindOf([ConnectivityResult.vpn]), ConnectionKind.mobile);
      expect(connectionKindOf([ConnectivityResult.none]), ConnectionKind.none);
      expect(connectionKindOf(const []), ConnectionKind.none);
    });
  });
}
