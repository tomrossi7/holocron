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

  test "a source's id can be used once in a book, however the entry is added" do
    [ nil, "First Harbor" ].each do |source|
      recording(source:, external_id: "1").save!

      assert_database_refuses("recorded only once") { recording(source:, external_id: "1").save! }
    end
  end

  test "a draft doesn't use up its source's id, but posting it would" do
    JournalEntry.insert!({ book_id: books(:studio).id, date: "2024-01-01", description: "Draft", source: "First Harbor", external_id: "1" })
    draft = JournalEntry.find_by!(external_id: "1")
    draft.postings.create!(account: accounts(:hosting), amount_cents: 5_00)
    draft.postings.create!(account: accounts(:checking), amount_cents: -5_00)

    recording(external_id: "1").save!(context: :recording)
    assert_database_refuses("recorded only once") { draft.update_column(:posted, true) }
    assert_database_refuses("recorded only once") { JournalEntry.connection.execute "UPDATE OR REPLACE journal_entries SET posted = 1 WHERE id = #{draft.id}" }
  end

  test "different sources can use the same id" do
    recording(external_id: "1").save!(context: :recording)

    assert recording(external_id: "1", source: "Bayside", date: "2024-03-01").valid?(:recording)
    assert_not recording(external_id: "1", date: "2024-03-01").valid?(:recording)
  end

  test "a source's id stays used, whatever the recorder says is distinct" do
    entry = recording(external_id: "1").tap { it.save!(context: :recording) }

    assert_not recording(external_id: "1", distinct_from: [ entry.id ]).valid?(:recording)
  end

  test "a repeated amount on the same date needs every similar entry to be named" do
    first = recording.tap { it.save!(context: :recording) }
    assert_not recording.valid?(:recording)

    second = recording(distinct_from: [ first.id ]).tap { it.save!(context: :recording) }
    assert_not recording(distinct_from: [ first.id, 0 ]).valid?(:recording)
    assert recording(distinct_from: [ first.id, second.id ]).valid?(:recording)
  end

  test "only another source's dates are expected to differ" do
    recording(date: "2024-01-10").save!(context: :recording)

    assert recording(date: "2024-01-11").valid?(:recording)
    assert_not recording(date: "2024-01-15", source: "Bayside").valid?(:recording)
    assert_not recording(date: "2024-01-05", source: "Bayside").valid?(:recording)
    assert recording(date: "2024-01-16", source: "Bayside").valid?(:recording)
  end

  test "a transfer is recognized from the second bank's side" do
    recording(amounts: { savings: 500_00, checking: -500_00 }).save!(context: :recording)

    assert_not recording(source: "Bayside", date: "2024-01-02", amounts: { savings: 500_00, credit_card: -500_00 }).valid?(:recording)
  end

  test "a reversal isn't mistaken for the original, but the same payment split differently is questioned" do
    recording(amounts: { hosting: 30_00, interest: 20_00, checking: -50_00 }).save!(context: :recording)

    assert recording(amounts: { hosting: -30_00, interest: -20_00, checking: 50_00 }).valid?(:recording)
    assert_not recording(amounts: { hosting: 50_00, checking: -50_00 }).valid?(:recording)
  end

  test "similar entries are only questioned when recording" do
    2.times { post "2024-01-01", checking: 100_00, subscriptions: -100_00 }

    assert_equal 200_00, accounts(:checking).balance(Date.new(2024, 1, 1))
  end

  test "an entry says who recorded it, and explains itself when it has no source record" do
    assert_not recording(recorded_by: " ").valid?(:recording)
    assert_not recording(source: nil).valid?(:recording)
    assert_not recording(source: nil, source_record: nil, external_id: "1", notes: "Annual depreciation").valid?(:recording)
    assert_not recording(source: nil, source_record: nil).valid?(:recording)
    assert recording(source: nil, source_record: nil, notes: "Annual depreciation").valid?(:recording)
  end

  private
    def recording(amounts: { hosting: 5_00, checking: -5_00 }, **attributes)
      books(:studio).journal_entries.new(date: "2024-01-01", description: "Hosting", source: "First Harbor", source_record: "HOST CO -5.00",
        recorded_by: "Test agent", postings_attributes: amounts.map { |name, amount_cents| { account: accounts(name), amount_cents: } }, **attributes)
    end

    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { JournalEntry.transaction(requires_new: true) { change.call } }
      assert_match message, error.message
    end
end
