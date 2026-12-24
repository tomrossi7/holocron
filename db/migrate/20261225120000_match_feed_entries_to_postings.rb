# SQLite only, like the other triggers. Neither a posting nor what a source reported can
# change, so checking them once, when they're matched, is enough.
class MatchFeedEntriesToPostings < ActiveRecord::Migration[8.1]
  def up
    # add_reference would make Rails rebuild the table, which drops its triggers.
    execute "ALTER TABLE feed_entries ADD COLUMN posting_id integer REFERENCES postings (id)"
    add_index :feed_entries, :posting_id, unique: true

    execute "DROP TRIGGER feed_entries_never_change"

    # Compares values because a list of columns, as in UPDATE OF, misses changes to rowid, which is the id.
    execute <<~SQL
      CREATE TRIGGER feed_entries_never_change BEFORE UPDATE ON feed_entries
      WHEN (NEW.id, NEW.book_id, NEW.account_id, NEW.import_id, NEW.date, NEW.description, NEW.amount_cents, NEW.source, NEW.external_id, NEW.metadata, NEW.created_at)
        IS NOT (OLD.id, OLD.book_id, OLD.account_id, OLD.import_id, OLD.date, OLD.description, OLD.amount_cents, OLD.source, OLD.external_id, OLD.metadata, OLD.created_at)
      BEGIN SELECT RAISE(ABORT, 'feed entries never change'); END
    SQL

    execute <<~SQL
      CREATE TRIGGER feed_entries_start_unmatched BEFORE INSERT ON feed_entries WHEN NEW.posting_id IS NOT NULL
      BEGIN SELECT RAISE(ABORT, 'feed entries start unmatched'); END
    SQL

    execute <<~SQL
      CREATE TRIGGER feed_entries_match_the_same_activity BEFORE UPDATE ON feed_entries
      WHEN NEW.posting_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM postings JOIN journal_entries ON journal_entries.id = postings.journal_entry_id
        WHERE postings.id = NEW.posting_id AND postings.account_id = NEW.account_id
          AND postings.amount_cents = NEW.amount_cents AND journal_entries.posted
      )
      BEGIN SELECT RAISE(ABORT, 'a match needs a posted amount equal to the feed entry in the same account'); END
    SQL

    # Otherwise UPDATE OR REPLACE would match a posting by deleting the feed entry that has it.
    execute <<~SQL
      CREATE TRIGGER feed_entries_never_share_a_posting BEFORE UPDATE ON feed_entries
      WHEN EXISTS (SELECT 1 FROM feed_entries WHERE posting_id = NEW.posting_id AND id <> NEW.id)
      BEGIN SELECT RAISE(ABORT, 'a posting is matched only once'); END
    SQL

    # Otherwise someone working from an old copy could replace a match they haven't seen.
    execute <<~SQL
      CREATE TRIGGER feed_entries_unmatch_before_matching_again BEFORE UPDATE ON feed_entries
      WHEN OLD.posting_id IS NOT NULL AND NEW.posting_id <> OLD.posting_id
      BEGIN SELECT RAISE(ABORT, 'a match is undone before another is made'); END
    SQL
  end

  # Removing the column would erase every match, and make Rails rebuild the table and drop its triggers.
  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
