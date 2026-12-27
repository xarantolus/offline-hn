CREATE TABLE "stories" ("id" INTEGER NOT NULL, "title" TEXT NOT NULL, "url" TEXT NULL, "domain" TEXT NULL, "by" TEXT NULL, "points" INTEGER NULL, "comment_count" INTEGER NOT NULL DEFAULT 0, "time" INTEGER NULL, "type" TEXT NOT NULL DEFAULT 'story', "body" TEXT NULL, "first_seen" INTEGER NOT NULL, "last_seen" INTEGER NOT NULL, "comments_fetched_at" INTEGER NULL, "read" INTEGER NOT NULL DEFAULT 0 CHECK ("read" IN (0, 1)), "saved" INTEGER NOT NULL DEFAULT 0 CHECK ("saved" IN (0, 1)), "saved_at" INTEGER NULL, "hidden" INTEGER NOT NULL DEFAULT 0 CHECK ("hidden" IN (0, 1)), PRIMARY KEY ("id"));
CREATE TABLE "comments" ("id" INTEGER NOT NULL, "story_id" INTEGER NOT NULL REFERENCES stories (id) ON DELETE CASCADE, "parent_id" INTEGER NULL, "author" TEXT NULL, "html" TEXT NULL, "time" INTEGER NULL, "position" INTEGER NOT NULL, "depth" INTEGER NOT NULL, "dead" INTEGER NOT NULL DEFAULT 0 CHECK ("dead" IN (0, 1)), "deleted" INTEGER NOT NULL DEFAULT 0 CHECK ("deleted" IN (0, 1)), PRIMARY KEY ("id"));
CREATE TABLE "feed_snapshots" ("fetch_id" INTEGER NOT NULL, "feed_kind" TEXT NOT NULL, "story_id" INTEGER NOT NULL, "rank" INTEGER NOT NULL, "fetched_at" INTEGER NOT NULL, "published" INTEGER NOT NULL DEFAULT 1 CHECK ("published" IN (0, 1)), PRIMARY KEY ("fetch_id", "story_id"));
CREATE TABLE "page_copies" ("story_id" INTEGER NOT NULL REFERENCES stories (id) ON DELETE CASCADE, "kind" TEXT NOT NULL, "relative_path" TEXT NULL, "bytes" INTEGER NOT NULL DEFAULT 0, "captured_at" INTEGER NOT NULL, "status" TEXT NOT NULL, "error" TEXT NULL, "last_opened_at" INTEGER NULL, PRIMARY KEY ("story_id"));
CREATE TABLE "link_copies" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "url" TEXT NOT NULL UNIQUE, "kind" TEXT NOT NULL DEFAULT 'mhtml', "relative_path" TEXT NULL, "bytes" INTEGER NOT NULL DEFAULT 0, "captured_at" INTEGER NOT NULL DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)), "status" TEXT NOT NULL DEFAULT 'pending', "error" TEXT NULL, "last_opened_at" INTEGER NULL);
CREATE TABLE "link_references" ("story_id" INTEGER NOT NULL REFERENCES stories (id) ON DELETE CASCADE, "link_id" INTEGER NOT NULL REFERENCES link_copies (id) ON DELETE CASCADE, PRIMARY KEY ("story_id", "link_id"));
CREATE TABLE "thread_states" ("story_id" INTEGER NOT NULL REFERENCES stories (id) ON DELETE CASCADE, "last_opened_at" INTEGER NOT NULL, "seen_up_to_comment_time" INTEGER NULL, "collapsed_ids" TEXT NOT NULL DEFAULT '', PRIMARY KEY ("story_id"));
CREATE TABLE "sync_runs" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "trigger" TEXT NOT NULL, "phase" TEXT NOT NULL, "started_at" INTEGER NOT NULL, "heartbeat_at" INTEGER NULL, "executing" INTEGER NOT NULL DEFAULT 0 CHECK ("executing" IN (0, 1)), "finished_at" INTEGER NULL, "outcome" TEXT NULL, "error" TEXT NULL, "connection" TEXT NULL, "stories_updated" INTEGER NOT NULL DEFAULT 0, "lists_refreshed" INTEGER NOT NULL DEFAULT 0 CHECK ("lists_refreshed" IN (0, 1)), "pruned_copies" INTEGER NOT NULL DEFAULT 0, "pruned_stories" INTEGER NOT NULL DEFAULT 0, "pruned_bytes" INTEGER NOT NULL DEFAULT 0);
CREATE TABLE "sync_items" ("run_id" INTEGER NOT NULL, "kind" TEXT NOT NULL, "story_id" INTEGER NOT NULL, "status" TEXT NOT NULL DEFAULT 'pending', "error" TEXT NULL, "bytes" INTEGER NOT NULL DEFAULT 0, "as_thread" INTEGER NOT NULL DEFAULT 0 CHECK ("as_thread" IN (0, 1)), PRIMARY KEY ("run_id", "kind", "story_id"));
CREATE TABLE "setting_entries" ("key" TEXT NOT NULL, "value" TEXT NOT NULL, PRIMARY KEY ("key"));
CREATE VIRTUAL TABLE story_search USING fts5(
    title, domain, "by", content='stories', content_rowid='id',
    tokenize='trigram');
CREATE INDEX comments_by_story ON comments (story_id, position);
CREATE INDEX snapshots_by_time ON feed_snapshots (feed_kind, fetched_at);
CREATE INDEX snapshots_by_story ON feed_snapshots (published, story_id);
CREATE TRIGGER story_search_insert AFTER INSERT ON stories BEGIN
    INSERT INTO story_search(rowid, title, domain, "by")
    VALUES (new.id, new.title, new.domain, new."by");
  END;
CREATE TRIGGER story_search_delete AFTER DELETE ON stories BEGIN
    INSERT INTO story_search(story_search, rowid, title, domain, "by")
    VALUES ('delete', old.id, old.title, old.domain, old."by");
  END;
CREATE TRIGGER story_search_update AFTER UPDATE OF title, domain, "by"
  ON stories BEGIN
    INSERT INTO story_search(story_search, rowid, title, domain, "by")
    VALUES ('delete', old.id, old.title, old.domain, old."by");
    INSERT INTO story_search(rowid, title, domain, "by")
    VALUES (new.id, new.title, new.domain, new."by");
  END;
