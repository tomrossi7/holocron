require "test_helper"

class JournalEntryTest < ActiveSupport::TestCase
  test "an unbalanced entry cannot be posted" do
    assert_no_difference -> { JournalEntry.count } do
      assert_raises(ActiveRecord::RecordInvalid) { post "2024-01-01", checking: 100_00, subscriptions: -99_99 }
    end
  end

  test "an entry needs at least two postings" do
    assert_raises(ActiveRecord::RecordInvalid) { post "2024-01-01", checking: 0 }
  end

  test "fractions of a cent are rejected rather than truncated" do
    assert_raises(ActiveRecord::RecordInvalid) { post "2024-01-01", checking: 10.5, subscriptions: -10.5 }
  end

  test "an entry cannot use another book's account" do
    assert_no_difference -> { JournalEntry.count } do
      assert_raises(ActiveRecord::InvalidForeignKey) do
        JournalEntry.transaction(requires_new: true) { post "2024-01-01", checking: 100_00, rent: -100_00 }
      end
    end
  end

  test "the database refuses to post an unbalanced entry when validations are skipped" do
    assert_no_difference -> { JournalEntry.count } do
      assert_database_refuses("posted entries must balance") do
        books(:studio).journal_entries.new(date: "2024-01-01", description: "Unbalanced", postings_attributes: [
          { account: accounts(:checking), book: books(:studio), amount_cents: 100_00 },
          { account: accounts(:subscriptions), book: books(:studio), amount_cents: -99_99 }
        ]).save!(validate: false)
      end
    end
  end

  test "the database refuses to post an entry without postings" do
    draft_id = JournalEntry.insert!({ book_id: books(:studio).id, date: "2024-01-01", description: "Empty" }, returning: :id).first["id"]

    assert_database_refuses("posted entries must balance") { JournalEntry.where(id: draft_id).update_all(posted: true) }
  end

  test "postings inserted in bulk count only once the database accepts the entry" do
    book_id = books(:studio).id
    journal_entry_id = JournalEntry.insert!({ book_id:, date: "2024-01-01", description: "Bulk" }, returning: :id).first["id"]
    Posting.insert_all!([ { book_id:, journal_entry_id:, account_id: accounts(:checking).id, amount_cents: 100_00 } ])

    assert_equal 0, accounts(:checking).balance(Date.new(2024, 1, 1))
    assert_database_refuses("posted entries must balance") { JournalEntry.where(id: journal_entry_id).update_all(posted: true) }
  end

  test "an entry cannot be inserted as posted or replace an existing one" do
    entry = post("2024-01-01", checking: 100_00, subscriptions: -100_00)
    attributes = { book_id: entry.book_id, date: "2020-01-01", description: "Backdated" }

    assert_database_refuses("entries must start new and unposted") { JournalEntry.insert_all!([ { **attributes, posted: true } ]) }
    assert_database_refuses("entries must start new and unposted") do
      JournalEntry.connection.execute <<~SQL
        REPLACE INTO journal_entries (id, book_id, date, description, created_at)
        VALUES (#{entry.id}, #{entry.book_id}, '2020-01-01', 'Backdated', '2020-01-01')
      SQL
    end
  end

  test "a posted entry's postings cannot be taken by another entry" do
    posting = post("2024-01-01", checking: 100_00, subscriptions: -100_00).postings.first
    draft_id = JournalEntry.insert!({ book_id: books(:rental).id, date: "2024-01-01", description: "Draft" }, returning: :id).first["id"]

    assert_database_refuses("posted entries are permanent") do
      Posting.connection.execute <<~SQL
        REPLACE INTO postings (id, book_id, journal_entry_id, account_id, amount_cents)
        VALUES (#{posting.id}, #{books(:rental).id}, #{draft_id}, #{accounts(:rent).id}, 1)
      SQL
    end
  end

  test "an unposted entry cannot take a posted entry's place" do
    entry = post("2024-01-01", checking: 100_00, subscriptions: -100_00)
    draft_id = JournalEntry.insert!({ book_id: entry.book_id, date: "2020-01-01", description: "Draft" }, returning: :id).first["id"]

    assert_database_refuses("entries keep their id") do
      JournalEntry.connection.execute "UPDATE OR REPLACE journal_entries SET id = #{entry.id} WHERE id = #{draft_id}"
    end
  end

  test "an entry is either posted or not" do
    draft_id = JournalEntry.insert!({ book_id: books(:studio).id, date: "2024-01-01", description: "Draft" }, returning: :id).first["id"]
    Posting.insert_all!({ checking: 1, hosting: -1 }.map { |name, amount_cents|
      { book_id: books(:studio).id, journal_entry_id: draft_id, account_id: accounts(name).id, amount_cents: }
    })

    [ "2", "-0.0" ].each do |value|
      assert_database_refuses("CHECK constraint failed") { JournalEntry.connection.execute "UPDATE journal_entries SET posted = #{value}" }
    end
  end

  test "the database refuses a fraction of a cent" do
    entry_id = JournalEntry.insert!({ book_id: books(:studio).id, date: "2024-01-01", description: "Draft" }, returning: :id).first["id"]

    assert_database_refuses("CHECK constraint failed") do
      Posting.connection.execute <<~SQL
        INSERT INTO postings (book_id, journal_entry_id, account_id, amount_cents)
        VALUES (#{books(:studio).id}, #{entry_id}, #{accounts(:checking).id}, 10.5)
      SQL
    end
  end

  test "a posting without an entry is invalid" do
    assert_not Posting.new(account: accounts(:checking), amount_cents: 1).valid?
  end

  test "posted entries cannot be changed, extended or deleted, even in bulk" do
    entry = post("2024-01-01", checking: 100_00, subscriptions: -100_00)
    posting = { book_id: entry.book_id, journal_entry_id: entry.id, account_id: accounts(:checking).id, amount_cents: 1 }

    [
      -> { entry.update!(date: "2023-01-01") },
      -> { entry.postings.create!(account: accounts(:checking), amount_cents: 1) },
      -> { Posting.insert_all!([ posting ]) },
      -> { JournalEntry.update_all(posted: false) },
      -> { JournalEntry.update_all(description: "Changed") },
      -> { Posting.update_all(amount_cents: 0) },
      -> { Posting.delete_all },
      -> { JournalEntry.delete_all }
    ].each { |change| assert_database_refuses("posted entries are permanent", &change) }
  end

  test "the same external record cannot be posted twice in a book" do
    attributes = { date: "2024-01-01", description: "Imported", external_id: "wave-1" }
    postings = { checking: 100_00, subscriptions: -100_00 }.map { |name, cents| { account: accounts(name), amount_cents: cents } }
    books(:studio).journal_entries.create!(**attributes, postings_attributes: postings)

    assert_raises(ActiveRecord::RecordNotUnique) do
      JournalEntry.transaction(requires_new: true) { books(:studio).journal_entries.create!(**attributes, postings_attributes: postings) }
    end
  end

  private
    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { JournalEntry.transaction(requires_new: true) { change.call } }
      assert_match message, error.message
    end
end
