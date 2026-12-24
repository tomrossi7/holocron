# SQLite only. Another database needs its own version of these rules: an entry is
# posted only if its postings balance, and nothing about it changes afterwards,
# including the kind of account it was posted to.
#
# SQLite doesn't run delete triggers for the rows that REPLACE removes, so the
# insert and update triggers also refuse to take over an existing row's id.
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
    journal_entries_keep_their_id: <<~SQL,
      BEFORE UPDATE ON journal_entries WHEN NEW.id <> OLD.id
      BEGIN SELECT RAISE(ABORT, 'entries keep their id'); END
    SQL
    posted_journal_entries_gain_no_postings: <<~SQL,
      BEFORE INSERT ON postings
      WHEN (SELECT posted FROM journal_entries WHERE id = NEW.journal_entry_id) OR EXISTS (SELECT 1 FROM postings WHERE id = NEW.id)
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
    postings_are_never_deleted: <<~SQL,
      BEFORE DELETE ON postings
      BEGIN SELECT RAISE(ABORT, 'posted entries are permanent'); END
    SQL
    accounts_keep_their_kind: <<~SQL,
      BEFORE UPDATE ON accounts WHEN NEW.kind <> OLD.kind OR NEW.id <> OLD.id
      BEGIN SELECT RAISE(ABORT, 'accounts keep their kind'); END
    SQL
    accounts_are_never_replaced: <<~SQL
      BEFORE INSERT ON accounts WHEN EXISTS (SELECT 1 FROM accounts WHERE id = NEW.id)
      BEGIN SELECT RAISE(ABORT, 'accounts keep their kind'); END
    SQL
  }

  def up
    # SQLite would otherwise store a fraction of a cent in an integer column, or 2 in a boolean.
    add_check_constraint :postings, "typeof(amount_cents) = 'integer'", name: "amount_cents_is_an_integer"
    add_check_constraint :journal_entries, "typeof(posted) = 'integer' AND posted IN (0, 1)", name: "posted_is_a_boolean"

    TRIGGERS.each { |name, body| execute "CREATE TRIGGER #{name} #{body}" }
  end

  def down
    TRIGGERS.each_key { execute "DROP TRIGGER #{it}" }
    remove_check_constraint :journal_entries, name: "posted_is_a_boolean"
    remove_check_constraint :postings, name: "amount_cents_is_an_integer"
  end
end
