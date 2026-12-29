import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/sync/schedule_policy.dart';
import 'package:workmanager/workmanager.dart';

/// What a new sync does about one already waiting or running.
enum ExistingSync {
  /// Leaves it to serve this request too.
  join,

  /// Takes the place of one that is only waiting for its conditions (a
  /// charger, Wi-Fi), since this one has its own.
  replace,

  /// Starts once it is done. For a job queueing its own successor.
  runAfter,
}

/// What the app asks of the operating system's job scheduler. The tasks it
/// registers only ever enqueue [syncWork]; fetching happens there and nowhere
/// else.
abstract interface class WorkQueue {
  Future<void> enqueueSync(
    SyncTrigger trigger,
    WorkRequirements requirements, {
    ExistingSync existing = ExistingSync.join,
  });

  /// Replaces the pending daily trigger, or with [afterRun] queues the next
  /// one behind the daily task that is running: replacing a running task
  /// cancels it.
  Future<void> scheduleDaily(
    Duration delay,
    WorkRequirements requirements, {
    bool afterRun = false,
  });

  Future<void> schedulePeriodic(Duration every, WorkRequirements requirements);

  /// Cancels the sync waiting or running; what is running is told to stop.
  Future<void> cancelSync();

  Future<void> cancelPeriodic();
}

abstract final class SyncTasks {
  static const syncWork = 'sync';
  static const dailyWork = 'sync:daily';
  static const periodicWork = 'sync:periodic';

  /// The native time-change receiver enqueues this one under [rescheduleWork];
  /// both strings are repeated in `TimeChangeReceiver.kt`.
  static const rescheduleWork = 'sync:reschedule';

  static const sync = 'sync';
  static const daily = 'daily';
  static const periodic = 'periodic';
  static const reschedule = 'reschedule';

  static const triggerKey = 'trigger';
}

class WorkmanagerQueue implements WorkQueue {
  const WorkmanagerQueue();

  static const _backoff = Duration(seconds: 10);

  @override
  Future<void> enqueueSync(
    SyncTrigger trigger,
    WorkRequirements requirements, {
    ExistingSync existing = ExistingSync.join,
  }) => Workmanager().registerOneOffTask(
    SyncTasks.syncWork,
    SyncTasks.sync,
    inputData: {SyncTasks.triggerKey: trigger.name},
    constraints: _constraints(requirements),
    existingWorkPolicy: switch (existing) {
      ExistingSync.join => ExistingWorkPolicy.keep,
      ExistingSync.replace => ExistingWorkPolicy.replace,
      ExistingSync.runAfter => ExistingWorkPolicy.update,
    },
    backoffPolicy: BackoffPolicy.linear,
    backoffPolicyDelay: _backoff,
  );

  @override
  Future<void> scheduleDaily(
    Duration delay,
    WorkRequirements requirements, {
    bool afterRun = false,
  }) => Workmanager().registerOneOffTask(
    SyncTasks.dailyWork,
    SyncTasks.daily,
    initialDelay: delay,
    constraints: _constraints(requirements),
    existingWorkPolicy: afterRun
        ? ExistingWorkPolicy.update
        : ExistingWorkPolicy.replace,
  );

  @override
  Future<void> schedulePeriodic(
    Duration every,
    WorkRequirements requirements,
  ) => Workmanager().registerPeriodicTask(
    SyncTasks.periodicWork,
    SyncTasks.periodic,
    frequency: every,
    constraints: _constraints(requirements),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
  );

  @override
  Future<void> cancelSync() =>
      Workmanager().cancelByUniqueName(SyncTasks.syncWork);

  @override
  Future<void> cancelPeriodic() =>
      Workmanager().cancelByUniqueName(SyncTasks.periodicWork);

  Constraints _constraints(WorkRequirements requirements) => Constraints(
    networkType: requirements.network == NetworkRequirement.unmetered
        ? NetworkType.unmetered
        : NetworkType.connected,
    requiresCharging: requirements.charging,
  );
}
