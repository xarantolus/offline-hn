import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:offline_hn/data/db/tables.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/common.dart';

part 'database.g.dart';

const databaseFileName = 'offline_hn.sqlite';

void configureConnection(CommonDatabase db) {
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA busy_timeout = 5000');
  db.execute('PRAGMA synchronous = NORMAL');
}

/// Trigram index over the plain-text fields of a story, kept in step by
/// triggers so no write path has to know about it.
const storySearchIndexStatements = [
  '''CREATE VIRTUAL TABLE story_search USING fts5(
    title, domain, "by", content='stories', content_rowid='search_key',
    tokenize='trigram')''',
  '''CREATE TRIGGER story_search_insert AFTER INSERT ON stories BEGIN
    INSERT INTO story_search(rowid, title, domain, "by")
    VALUES (new.search_key, new.title, new.domain, new."by");
  END''',
  '''CREATE TRIGGER story_search_delete AFTER DELETE ON stories BEGIN
    INSERT INTO story_search(story_search, rowid, title, domain, "by")
    VALUES ('delete', old.search_key, old.title, old.domain, old."by");
  END''',
  '''CREATE TRIGGER story_search_update AFTER UPDATE OF title, domain, "by"
  ON stories BEGIN
    INSERT INTO story_search(story_search, rowid, title, domain, "by")
    VALUES ('delete', old.search_key, old.title, old.domain, old."by");
    INSERT INTO story_search(rowid, title, domain, "by")
    VALUES (new.search_key, new.title, new.domain, new."by");
  END''',
  "INSERT INTO story_search(story_search) VALUES ('rebuild')",
];

@DriftDatabase(
  tables: [
    Stories,
    Comments,
    FeedSnapshots,
    PageCopies,
    LinkCopies,
    LinkReferences,
    ThreadStates,
    SyncRuns,
    SyncItems,
    SettingEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.connection);

  /// Safe to call from the UI isolate and from a background isolate that has
  /// plugins registered (`DartPluginRegistrant.ensureInitialized()`).
  ///
  /// The first caller in the process spawns one database isolate that owns the
  /// only SQLite connection and registers it by name; every later caller
  /// connects to it. That is also what makes `watch()` streams in the UI see
  /// writes made by a background isolate, which separate connections would
  /// not report.
  factory AppDatabase.open() => AppDatabase(
    driftDatabase(
      name: 'offline_hn',
      native: DriftNativeOptions(
        databasePath: () async => p.join(
          (await getApplicationSupportDirectory()).path,
          databaseFileName,
        ),
        shareAcrossIsolates: true,
        setup: configureConnection,
      ),
    ),
  );

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createSearchIndex();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) await m.addColumn(syncRuns, syncRuns.heartbeatAt);
      if (from < 3) await m.addColumn(syncRuns, syncRuns.executing);
      if (from < 4) await m.addColumn(stories, stories.savedAt);
      if (from < 6) {
        await m.createTable(linkCopies);
        await m.createTable(linkReferences);
      }
      if (from < 7) {
        await m.addColumn(syncRuns, syncRuns.connection);
        await m.addColumn(syncRuns, syncRuns.storiesUpdated);
        await m.addColumn(syncRuns, syncRuns.listsRefreshed);
        await m.addColumn(syncRuns, syncRuns.prunedCopies);
        await m.addColumn(syncRuns, syncRuns.prunedStories);
        await m.addColumn(syncRuns, syncRuns.prunedBytes);
        await m.addColumn(syncItems, syncItems.bytes);
        await m.addColumn(syncItems, syncItems.asThread);
      }
      if (from < 8) {
        await m.addColumn(feedSnapshots, feedSnapshots.published);
        await m.createIndex(snapshotsByStory);
      }
      if (from < 9) await _addReferences(m);
      if (from < 10) await _nameItemsBySite(m);
    },
    // Not in the connection setup: migrations rebuild tables with the
    // references off, as SQLite asks.
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
  );

  /// SQLite adds a reference only by rebuilding the table. Rows whose story or
  /// link is already gone would break it, so they go first; files they named
  /// are left for the pruning to find.
  Future<void> _addReferences(Migrator m) async {
    for (final table in [
      'comments',
      'page_copies',
      'link_references',
      'thread_states',
    ]) {
      await customStatement(
        'DELETE FROM $table WHERE story_id NOT IN (SELECT id FROM stories)',
      );
    }
    await customStatement(
      'DELETE FROM link_references '
      'WHERE link_id NOT IN (SELECT id FROM link_copies)',
    );
    for (final table in <TableInfo<Table, Object?>>[
      comments,
      pageCopies,
      linkReferences,
      threadStates,
    ]) {
      await m.alterTable(TableMigration(table));
    }
  }

  /// Items were numbers while Hacker News was the only site: 8863 becomes
  /// "hn-8863". The search index follows a new column, so it is built again.
  Future<void> _nameItemsBySite(Migrator m) async {
    for (final trigger in ['insert', 'delete', 'update']) {
      await customStatement('DROP TRIGGER IF EXISTS story_search_$trigger');
    }
    await customStatement('DROP TABLE IF EXISTS story_search');

    Expression<String> named(String column) =>
        CustomExpression("'hn-' || $column");
    await m.alterTable(
      TableMigration(
        stories,
        newColumns: [stories.searchKey, stories.commentsFetchedCount],
        columnTransformer: {stories.id: named('id')},
      ),
    );
    await m.alterTable(
      TableMigration(
        comments,
        columnTransformer: {
          comments.id: named('id'),
          comments.storyId: named('story_id'),
          // Used to name the story at the top of the thread.
          comments.parentId: const CustomExpression<String>(
            "CASE depth WHEN 0 THEN NULL ELSE 'hn-' || parent_id END",
          ),
        },
      ),
    );
    await m.alterTable(
      TableMigration(
        threadStates,
        columnTransformer: {
          threadStates.storyId: named('story_id'),
          threadStates.collapsedIds: const CustomExpression<String>(
            "CASE collapsed_ids WHEN '' THEN '' "
            "ELSE 'hn-' || replace(collapsed_ids, ',', ',hn-') END",
          ),
        },
      ),
    );
    for (final (table, storyId) in [
      (feedSnapshots as TableInfo<Table, Object?>, feedSnapshots.storyId),
      (pageCopies, pageCopies.storyId),
      (linkReferences, linkReferences.storyId),
    ]) {
      await m.alterTable(
        TableMigration(table, columnTransformer: {storyId: named('story_id')}),
      );
    }
    await m.alterTable(
      TableMigration(
        syncItems,
        columnTransformer: {
          syncItems.target: const CustomExpression<String>(
            "CASE kind WHEN 'link' THEN '' ELSE 'hn-' END || story_id",
          ),
        },
      ),
    );
    await _createSearchIndex();
  }

  Future<void> _createSearchIndex() async {
    for (final statement in storySearchIndexStatements) {
      await customStatement(statement);
    }
  }
}
