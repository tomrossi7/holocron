class AddProvenanceToJournalEntries < ActiveRecord::Migration[8.1]
  def up
    add_column :journal_entries, :source, :string
    add_column :journal_entries, :source_record, :text
    add_column :journal_entries, :recorded_by, :string

    # Two sources can use the same id. SQL treats nulls as different from each other,
    # so without COALESCE the ids of entries that have no source could repeat.
    remove_index :journal_entries, [ :book_id, :external_id ], unique: true
    add_index :journal_entries, "book_id, COALESCE(source, ''), external_id", unique: true, where: "posted", name: "index_journal_entries_on_external_id"

    # Otherwise UPDATE OR REPLACE would post an entry by deleting the one that has its id.
    execute <<~SQL
      CREATE TRIGGER posted_journal_entries_keep_their_external_id BEFORE UPDATE ON journal_entries
      WHEN NEW.posted AND EXISTS (
        SELECT 1 FROM journal_entries WHERE posted AND id <> NEW.id AND book_id = NEW.book_id
          AND COALESCE(source, '') = COALESCE(NEW.source, '') AND external_id = NEW.external_id
      )
      BEGIN SELECT RAISE(ABORT, 'a source''s id is recorded only once'); END
    SQL
  end

  # Removing a column would make Rails rebuild the table and drop its triggers. It would
  # also erase where posted entries came from.
  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
