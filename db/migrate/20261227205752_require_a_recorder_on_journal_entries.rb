class RequireARecorderOnJournalEntries < ActiveRecord::Migration[8.2]
  # Entries that nobody recorded can't meet this. Nothing is legacy yet, so they go.
  def up
    unrecorded = "SELECT id FROM journal_entries WHERE recorded_by_id IS NULL"
    execute "UPDATE feed_entries SET posting_id = NULL WHERE posting_id IN (SELECT id FROM postings WHERE journal_entry_id IN (#{unrecorded}))"
    execute "DELETE FROM postings WHERE journal_entry_id IN (#{unrecorded})"
    execute "DELETE FROM journal_entries WHERE recorded_by_id IS NULL"

    change_column_null :journal_entries, :recorded_by_id, false
    remove_index :journal_entries, name: "index_journal_entries_on_external_id"
    add_index :journal_entries, [ :book_id, :source, :external_id ], unique: true
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
