import 'package:drift/drift.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/model/sync_target.dart';
import 'package:offline_hn/data/policy/run_policy.dart';

class SyncProgress {
  const SyncProgress({
    required this.runId,
    required this.trigger,
    required this.phase,
    this.commentsTotal = 0,
    this.commentsDone = 0,
    this.pagesTotal = 0,
    this.pagesDone = 0,
    this.linksTotal = 0,
    this.linksDone = 0,
    required this.heartbeatAt,
  });

  final int runId;
  final SyncTrigger trigger;
  final SyncPhase phase;
  final int commentsTotal;
  final int commentsDone;
  final int pagesTotal;
  final int pagesDone;
  final int linksTotal;
  final int linksDone;

  /// Of the items the current phase works through.
  int get total => switch (phase) {
    SyncPhase.pages => pagesTotal,
    SyncPhase.links => linksTotal,
    _ => commentsTotal,
  };
  int get done => switch (phase) {
    SyncPhase.pages => pagesDone,
    SyncPhase.links => linksDone,
    _ => commentsDone,
  };

  /// Last sign of life from whoever is running it.
  final DateTime heartbeatAt;
}

class SyncRepository {
  const SyncRepository(this._db);

  static const _runsKept = 20;

  final AppDatabase _db;

  /// Continues the unfinished run when it is recent enough, which is how a run
  /// cut off by the system picks up where it stopped. An older one is
  /// abandoned and a fresh run starts.
  ///
  /// A light refresh never resumes: it is asked for to get fresh text. A full
  /// update it finds unfinished stays open, to be continued afterwards. A run
  /// a process is still working on is returned whatever the trigger.
  Future<SyncRunRow> beginOrResume(SyncTrigger trigger, DateTime now) =>
      _db.transaction(() async {
        final open = await _openRuns();
        final working = open.where((r) => r.executing).firstOrNull;
        if (working != null) return working;
        final unfinished = _resumable(open, now);
        for (final run in open) {
          if (run.id != unfinished?.id) {
            await finish(run.id, SyncOutcome.abandoned, now);
          }
        }
        if (unfinished != null && !trigger.textOnly) return unfinished;
        final id = await _db
            .into(_db.syncRuns)
            .insert(
              SyncRunsCompanion.insert(
                trigger: trigger,
                phase: SyncPhase.ranking,
                startedAt: now,
                heartbeatAt: Value(now),
              ),
            );
        await _trimHistory(id);
        return (_db.select(
          _db.syncRuns,
        )..where((r) => r.id.equals(id))).getSingle();
      });

  /// Ends every unfinished run for good: the next one starts afresh.
  Future<void> abandonOpen(DateTime now) => _db.transaction(() async {
    for (final run in await _openRuns()) {
      await finish(run.id, SyncOutcome.abandoned, now);
    }
  });

  /// The full update that the next full trigger would continue.
  Future<SyncRunRow?> unfinishedFullUpdate(DateTime now) async =>
      _resumable(await _openRuns(), now);

  SyncRunRow? _resumable(List<SyncRunRow> open, DateTime now) => open
      .where((r) => !r.trigger.textOnly && canResumeRun(r.startedAt, now))
      .firstOrNull;

  /// Newest first.
  Future<List<SyncRunRow>> _openRuns() =>
      (_db.select(_db.syncRuns)
            ..where((r) => r.finishedAt.isNull())
            ..orderBy([(r) => OrderingTerm.desc(r.id)]))
          .get();

  Future<void> _trimHistory(int newestId) async {
    final cutoff = newestId - _runsKept;
    await (_db.delete(
      _db.syncRuns,
    )..where((r) => r.id.isSmallerOrEqualValue(cutoff))).go();
    await (_db.delete(
      _db.syncItems,
    )..where((i) => i.runId.isSmallerOrEqualValue(cutoff))).go();
  }

  Future<void> setPhase(int runId, SyncPhase phase, DateTime now) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        SyncRunsCompanion(phase: Value(phase), heartbeatAt: Value(now)),
      );

  /// Whether a process is working on the open run right now, as opposed to a
  /// run that is only waiting to be continued.
  Future<bool> isExecuting() async =>
      (await _openRuns()).any((run) => run.executing);

  Future<void> setExecuting(int runId, {required bool value}) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        SyncRunsCompanion(executing: Value(value)),
      );

  Future<void> recordConnection(int runId, ConnectionKind connection) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        SyncRunsCompanion(connection: Value(connection)),
      );

  Future<void> addStoriesUpdated(int runId, int count) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        SyncRunsCompanion.custom(
          storiesUpdated: _db.syncRuns.storiesUpdated + Constant(count),
        ),
      );

  Future<void> recordListsRefreshed(int runId) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        const SyncRunsCompanion(listsRefreshed: Value(true)),
      );

  Future<void> recordPruned(
    int runId, {
    required int copies,
    required int stories,
    required int bytes,
  }) => (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
    SyncRunsCompanion(
      prunedCopies: Value(copies),
      prunedStories: Value(stories),
      prunedBytes: Value(bytes),
    ),
  );

  Future<void> heartbeat(int runId, DateTime now) =>
      (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
        SyncRunsCompanion(heartbeatAt: Value(now)),
      );

  Future<void> finish(
    int runId,
    SyncOutcome outcome,
    DateTime now, {
    String? error,
  }) => (_db.update(_db.syncRuns)..where((r) => r.id.equals(runId))).write(
    SyncRunsCompanion(
      phase: Value(
        outcome == SyncOutcome.succeeded ? SyncPhase.done : SyncPhase.ranking,
      ),
      finishedAt: Value(now),
      outcome: Value(outcome),
      error: Value(error),
    ),
  );

  Future<void> enqueue(int runId, Iterable<SyncTarget> targets) =>
      _db.batch((batch) {
        batch.insertAll(_db.syncItems, [
          for (final target in targets)
            SyncItemsCompanion.insert(
              runId: runId,
              kind: target.kind,
              target: target.stored,
            ),
        ], mode: InsertMode.insertOrIgnore);
      });

  Future<List<StoryId>> pendingThreads(int runId) async => [
    for (final target in await _pending(runId, SyncItemKind.comments))
      if (target case ThreadTarget(:final storyId)) storyId,
  ];

  Future<List<StoryId>> pendingPages(int runId) async => [
    for (final target in await _pending(runId, SyncItemKind.page))
      if (target case PageTarget(:final storyId)) storyId,
  ];

  /// Numbers of link copies.
  Future<List<int>> pendingLinks(int runId) async => [
    for (final target in await _pending(runId, SyncItemKind.link))
      if (target case LinkTarget(:final linkId)) linkId,
  ];

  Future<List<SyncTarget>> _pending(int runId, SyncItemKind kind) async {
    final rows =
        await (_db.select(_db.syncItems)
              ..where(
                (i) =>
                    i.runId.equals(runId) &
                    i.kind.equalsValue(kind) &
                    i.status.equalsValue(SyncItemStatus.pending),
              )
              ..orderBy([(i) => OrderingTerm.asc(i.rowId)]))
            .get();
    return [for (final row in rows) SyncTarget.fromStored(kind, row.target)];
  }

  Future<Map<StoryId, SyncItemStatus>> threadStatuses(int runId) async {
    final rows =
        await (_db.select(_db.syncItems)..where(
              (i) =>
                  i.runId.equals(runId) &
                  i.kind.equalsValue(SyncItemKind.comments),
            ))
            .get();
    return {for (final row in rows) StoryId.fromStored(row.target): row.status};
  }

  Future<void> markItem(
    int runId,
    SyncTarget target,
    SyncItemStatus status,
    DateTime now, {
    String? error,
    int bytes = 0,
    bool asThread = false,
  }) => _db.transaction(() async {
    await (_db.update(_db.syncItems)..where(
          (i) =>
              i.runId.equals(runId) &
              i.kind.equalsValue(target.kind) &
              i.target.equals(target.stored),
        ))
        .write(
          SyncItemsCompanion(
            status: Value(status),
            error: Value(error),
            bytes: Value(bytes),
            asThread: Value(asThread),
          ),
        );
    await heartbeat(runId, now);
  });

  /// Leaves out light refreshes, which save no pages.
  Future<DateTime?> lastFullUpdate() async {
    final row =
        await (_lastSuccess()
              ..where((r) => r.trigger.equalsValue(SyncTrigger.refresh).not()))
            .getSingleOrNull();
    return row?.finishedAt;
  }

  Stream<DateTime?> watchLastSuccessfulSync() => _lastSuccess()
      .watchSingleOrNull()
      .map((row) => row?.finishedAt)
      .distinct();

  SimpleSelectStatement<$SyncRunsTable, SyncRunRow> _lastSuccess() =>
      _db.select(_db.syncRuns)
        ..where((r) => r.outcome.equalsValue(SyncOutcome.succeeded))
        ..orderBy([(r) => OrderingTerm.desc(r.finishedAt)])
        ..limit(1);

  /// Null when no run is in progress.
  Stream<SyncProgress?> watchProgress() => _db
      .customSelect(
        'SELECT r.id AS id, r."trigger" AS trigger, r.phase AS phase, '
        'COALESCE(r.heartbeat_at, r.started_at) AS heartbeat_at, '
        '(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?1) AS comments_total, '
        "(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?1 AND i.status <> 'pending') AS comments_done, "
        '(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?2) AS pages_total, '
        "(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?2 AND i.status <> 'pending') AS pages_done, "
        '(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?3) AS links_total, '
        "(SELECT COUNT(*) FROM sync_items i WHERE i.run_id = r.id AND i.kind = ?3 AND i.status <> 'pending') AS links_done "
        'FROM sync_runs r WHERE r.finished_at IS NULL ORDER BY r.id DESC LIMIT 1',
        variables: [
          Variable.withString(SyncItemKind.comments.name),
          Variable.withString(SyncItemKind.page.name),
          Variable.withString(SyncItemKind.link.name),
        ],
        readsFrom: {_db.syncRuns, _db.syncItems},
      )
      .watch()
      .map((rows) {
        if (rows.isEmpty) return null;
        final row = rows.first;
        return SyncProgress(
          runId: row.read<int>('id'),
          trigger: SyncTrigger.values.byName(row.read<String>('trigger')),
          phase: SyncPhase.values.byName(row.read<String>('phase')),
          commentsTotal: row.read<int>('comments_total'),
          commentsDone: row.read<int>('comments_done'),
          pagesTotal: row.read<int>('pages_total'),
          pagesDone: row.read<int>('pages_done'),
          linksTotal: row.read<int>('links_total'),
          linksDone: row.read<int>('links_done'),
          heartbeatAt: DateTime.fromMillisecondsSinceEpoch(
            row.read<int>('heartbeat_at') * 1000,
          ),
        );
      });
}
