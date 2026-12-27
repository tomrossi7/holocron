class RecordUsersOnJournalEntries < ActiveRecord::Migration[8.2]
  def change
    remove_column :journal_entries, :recorded_by, :string
    remove_column :journal_entries, :edited_by, :string
    add_reference :journal_entries, :recorded_by, foreign_key: { to_table: :users }
    add_reference :journal_entries, :edited_by, foreign_key: { to_table: :users }
  end
end
