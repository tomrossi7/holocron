class AddProvenanceToJournalEntries < ActiveRecord::Migration[8.1]
  def up
    add_column :journal_entries, :source, :string
    add_column :journal_entries, :source_record, :text
    add_column :journal_entries, :recorded_by, :string

    # Two sources can use the same id. SQL treats nulls as different from each other,
    # so without COALESCE the ids of entries that have no source could repeat.
    remove_index :journal_entries, [ :book_id, :external_id ], unique: true
    add_index :journal_entries, "book_id, COALESCE(source, ''), external_id", unique: true, where: "posted", name: "index_journal_entries_on_external_id"
  end

  # Removing a column would make Rails rebuild the table and drop its triggers. It would
  # also erase where posted entries came from.
  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
