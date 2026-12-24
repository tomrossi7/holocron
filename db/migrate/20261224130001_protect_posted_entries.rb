# SQLite only. Another database needs its own version of these rules: an entry is
# posted only if its postings balance, and nothing about it changes afterwards.
#
# Rails drops these triggers when it rebuilds a table, as change_column does, so a
# later migration that rebuilds one of these tables must create them again.
class ProtectPostedEntries < ActiveRecord::Migration[8.1]
  TRIGGERS = {
    journal_entries_start_unposted: <<~SQL,
      BEFORE INSERT ON journal_entries
      WHEN NEW.posted OR EXISTS (SELECT 1 FROM journal_entries WHERE id = NEW.id)
      BEGIN SELECT RAISE(ABORT, 'entries must start new and unposted'); END
    SQL
    journal_entries_balance_when_posted: <<~SQL,
      BEFORE UPDATE ON journal_entries
      WHEN NEW.posted AND (SELECT COUNT(*) < 2 OR SUM(amount_cents) <> 0 FROM postings WHERE journal_entry_id = NEW.id)
      BEGIN SELECT RAISE(ABORT, 'posted entries must balance'); END
    SQL
    posted_journal_entries_never_change: <<~SQL,
      BEFORE UPDATE ON journal_entries WHEN OLD.posted
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
    posted_journal_entries_gain_no_postings: <<~SQL,
      BEFORE INSERT ON postings
      WHEN (SELECT posted FROM journal_entries WHERE id = NEW.journal_entry_id)
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
    journal_entries_are_never_deleted: <<~SQL,
      BEFORE DELETE ON journal_entries
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
    postings_never_change: <<~SQL,
      BEFORE UPDATE ON postings
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
    postings_are_never_deleted: <<~SQL
      BEFORE DELETE ON postings
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
  }

  def up
    # SQLite would otherwise store a fraction of a cent in an integer column.
    add_check_constraint :postings, "typeof(amount_cents) = 'integer'"

    TRIGGERS.each { |name, body| execute "CREATE TRIGGER #{name} #{body}" }
  end

  def down
    TRIGGERS.each_key { execute "DROP TRIGGER #{it}" }
    remove_check_constraint :postings, "typeof(amount_cents) = 'integer'"
  end
end
