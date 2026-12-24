CREATE TABLE "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY);
CREATE TABLE "ar_internal_metadata" ("key" varchar NOT NULL PRIMARY KEY, "value" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE TABLE "books" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_books_on_name" ON "books" ("name") /*application='Holocron'*/;
CREATE TABLE "accounts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "book_id" integer NOT NULL, "name" varchar NOT NULL, "kind" varchar NOT NULL, "category" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_a9fc9e89e5"
FOREIGN KEY ("book_id")
  REFERENCES "books" ("id")
, CONSTRAINT chk_rails_d32171554b CHECK (kind IN ('asset', 'liability', 'equity', 'revenue', 'expense')));
CREATE INDEX "index_accounts_on_book_id" ON "accounts" ("book_id") /*application='Holocron'*/;
CREATE UNIQUE INDEX "index_accounts_on_book_id_and_name" ON "accounts" ("book_id", "name") /*application='Holocron'*/;
CREATE UNIQUE INDEX "index_accounts_on_id_and_book_id" ON "accounts" ("id", "book_id") /*application='Holocron'*/;
CREATE TABLE "postings" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "book_id" integer NOT NULL, "journal_entry_id" integer NOT NULL, "account_id" integer NOT NULL, "amount_cents" bigint NOT NULL, "description" varchar, CONSTRAINT "fk_rails_6cc4463454"
FOREIGN KEY ("account_id", "book_id")
  REFERENCES "accounts" ("id", "book_id")
, CONSTRAINT "fk_rails_256ea0f611"
FOREIGN KEY ("journal_entry_id", "book_id")
  REFERENCES "journal_entries" ("id", "book_id")
, CONSTRAINT "fk_rails_6769cc31cf"
FOREIGN KEY ("book_id")
  REFERENCES "books" ("id")
, CONSTRAINT amount_cents_is_an_integer CHECK (typeof(amount_cents) = 'integer'));
CREATE INDEX "index_postings_on_book_id" ON "postings" ("book_id") /*application='Holocron'*/;
CREATE INDEX "index_postings_on_journal_entry_id" ON "postings" ("journal_entry_id") /*application='Holocron'*/;
CREATE INDEX "index_postings_on_account_id" ON "postings" ("account_id") /*application='Holocron'*/;
CREATE TABLE "journal_entries" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "book_id" integer NOT NULL, "date" date NOT NULL, "description" varchar NOT NULL, "notes" text, "external_id" varchar, "posted" boolean DEFAULT FALSE NOT NULL, "created_at" datetime(6) NOT NULL, "source" varchar /*application='Holocron'*/, "source_record" text /*application='Holocron'*/, "recorded_by" varchar /*application='Holocron'*/, CONSTRAINT "fk_rails_42c38ff434"
FOREIGN KEY ("book_id")
  REFERENCES "books" ("id")
, CONSTRAINT posted_is_a_boolean CHECK (typeof(posted) = 'integer' AND posted IN (0, 1)));
CREATE INDEX "index_journal_entries_on_book_id" ON "journal_entries" ("book_id") /*application='Holocron'*/;
CREATE INDEX "index_journal_entries_on_book_id_and_date" ON "journal_entries" ("book_id", "date") /*application='Holocron'*/;
CREATE UNIQUE INDEX "index_journal_entries_on_id_and_book_id" ON "journal_entries" ("id", "book_id") /*application='Holocron'*/;
CREATE TRIGGER journal_entries_start_unposted BEFORE INSERT ON journal_entries
WHEN NEW.posted OR EXISTS (SELECT 1 FROM journal_entries WHERE id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'entries must start new and unposted'); END;
CREATE TRIGGER journal_entries_balance_when_posted BEFORE UPDATE ON journal_entries
WHEN NEW.posted AND (SELECT COUNT(*) < 2 OR SUM(amount_cents) <> 0 FROM postings WHERE journal_entry_id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'posted entries must balance'); END;
CREATE TRIGGER posted_journal_entries_never_change BEFORE UPDATE ON journal_entries WHEN OLD.posted
BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END;
CREATE TRIGGER journal_entries_keep_their_id BEFORE UPDATE ON journal_entries WHEN NEW.id <> OLD.id
BEGIN SELECT RAISE(ABORT, 'entries keep their id'); END;
CREATE TRIGGER posted_journal_entries_gain_no_postings BEFORE INSERT ON postings
WHEN (SELECT posted FROM journal_entries WHERE id = NEW.journal_entry_id) OR EXISTS (SELECT 1 FROM postings WHERE id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END;
CREATE TRIGGER journal_entries_are_never_deleted BEFORE DELETE ON journal_entries
BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END;
CREATE TRIGGER postings_never_change BEFORE UPDATE ON postings
BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END;
CREATE TRIGGER postings_are_never_deleted BEFORE DELETE ON postings
BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END;
CREATE TRIGGER accounts_keep_their_kind BEFORE UPDATE ON accounts WHEN NEW.kind <> OLD.kind OR NEW.id <> OLD.id
BEGIN SELECT RAISE(ABORT, 'accounts keep their kind'); END;
CREATE TRIGGER accounts_are_never_replaced BEFORE INSERT ON accounts WHEN EXISTS (SELECT 1 FROM accounts WHERE id = NEW.id)
BEGIN SELECT RAISE(ABORT, 'accounts keep their kind'); END;
CREATE UNIQUE INDEX "index_journal_entries_on_external_id" ON "journal_entries" (book_id, COALESCE(source, ''), external_id) WHERE posted /*application='Holocron'*/;
CREATE TRIGGER posted_journal_entries_keep_their_external_id BEFORE UPDATE ON journal_entries
WHEN NEW.posted AND EXISTS (
  SELECT 1 FROM journal_entries WHERE posted AND id <> NEW.id AND book_id = NEW.book_id
    AND COALESCE(source, '') = COALESCE(NEW.source, '') AND external_id = NEW.external_id
)
BEGIN SELECT RAISE(ABORT, 'a source''s id is recorded only once'); END;
CREATE TABLE "feed_entries" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "book_id" integer NOT NULL, "account_id" integer NOT NULL, "import_id" varchar NOT NULL, "date" date NOT NULL, "description" varchar NOT NULL, "amount_cents" bigint NOT NULL, "source" varchar NOT NULL, "external_id" varchar, "metadata" json, "created_at" datetime(6) NOT NULL, posting_id integer REFERENCES postings (id) /*application='Holocron'*/, CONSTRAINT "fk_rails_4039ed7d79"
FOREIGN KEY ("book_id")
  REFERENCES "books" ("id")
, CONSTRAINT "fk_rails_8b1d0b5a06"
FOREIGN KEY ("account_id", "book_id")
  REFERENCES "accounts" ("id", "book_id")
, CONSTRAINT feed_amount_cents_is_a_nonzero_integer CHECK (typeof(amount_cents) = 'integer' AND amount_cents <> 0));
CREATE INDEX "index_feed_entries_on_book_id" ON "feed_entries" ("book_id") /*application='Holocron'*/;
CREATE INDEX "index_feed_entries_on_import_id" ON "feed_entries" ("import_id") /*application='Holocron'*/;
CREATE INDEX "index_feed_entries_on_account_id_and_date" ON "feed_entries" ("account_id", "date") /*application='Holocron'*/;
CREATE UNIQUE INDEX "index_feed_entries_on_account_id_and_source_and_external_id" ON "feed_entries" ("account_id", "source", "external_id") /*application='Holocron'*/;
CREATE UNIQUE INDEX "index_feed_entries_on_posting_id" ON "feed_entries" ("posting_id") /*application='Holocron'*/;
CREATE TRIGGER feed_entries_never_change BEFORE UPDATE ON feed_entries
WHEN (NEW.id, NEW.book_id, NEW.account_id, NEW.import_id, NEW.date, NEW.description, NEW.amount_cents, NEW.source, NEW.external_id, NEW.metadata, NEW.created_at)
  IS NOT (OLD.id, OLD.book_id, OLD.account_id, OLD.import_id, OLD.date, OLD.description, OLD.amount_cents, OLD.source, OLD.external_id, OLD.metadata, OLD.created_at)
BEGIN SELECT RAISE(ABORT, 'feed entries never change'); END;
CREATE TRIGGER feed_entries_start_unmatched BEFORE INSERT ON feed_entries WHEN NEW.posting_id IS NOT NULL
BEGIN SELECT RAISE(ABORT, 'feed entries start unmatched'); END;
CREATE TRIGGER feed_entries_match_the_same_activity BEFORE UPDATE ON feed_entries
WHEN NEW.posting_id IS NOT NULL AND NOT EXISTS (
  SELECT 1 FROM postings JOIN journal_entries ON journal_entries.id = postings.journal_entry_id
  WHERE postings.id = NEW.posting_id AND postings.account_id = NEW.account_id
    AND postings.amount_cents = NEW.amount_cents AND journal_entries.posted
)
BEGIN SELECT RAISE(ABORT, 'a match needs a posted amount equal to the feed entry in the same account'); END;
CREATE TRIGGER feed_entries_never_share_a_posting BEFORE UPDATE ON feed_entries
WHEN EXISTS (SELECT 1 FROM feed_entries WHERE posting_id = NEW.posting_id AND id <> NEW.id)
BEGIN SELECT RAISE(ABORT, 'a posting is matched only once'); END;
CREATE TRIGGER feed_entries_unmatch_before_matching_again BEFORE UPDATE ON feed_entries
WHEN OLD.posting_id IS NOT NULL AND NEW.posting_id <> OLD.posting_id
BEGIN SELECT RAISE(ABORT, 'a match is undone before another is made'); END;
INSERT INTO "schema_migrations" (version) VALUES
('20261225120000'),
('20261224200000'),
('20261224180000'),
('20261224130001'),
('20261224130000');

