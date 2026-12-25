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

  test "a source's id can be used once in a book, however the entry is added" do
    [ nil, "First Harbor" ].each do |source|
      recording(source:, external_id: "1").save!

      assert_database_refuses("UNIQUE constraint failed") { recording(source:, external_id: "1").save! }
    end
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

  test "an edit changes only what it's given, and says who made it and when" do
    entry = record
    travel_to(entry.created_at.next_day) { assert edit(entry, date: "2024-01-03", edited_by: "Grace") }

    entry.reload
    assert_equal [ Date.new(2024, 1, 3), "Hosting", "Test agent", "Grace" ], [ entry.date, *entry.values_at(:description, :recorded_by, :edited_by) ]
    assert_operator entry.updated_at, :>, entry.created_at
    assert_equal({ "Hosting" => 5_00, "Checking" => -5_00 }, amounts(entry))
  end

  test "postings given to an edit are the complete list, and those with an id keep it" do
    FeedEntry.create!(account: accounts(:checking), import_id: "1", date: "2024-01-02", description: "Unmatched", amount_cents: -1_00, source: "First Harbor")
    entry = record
    hosting, checking = entry.postings.to_a
    assert edit(entry, postings: [ { account: accounts(:interest), amount_cents: 2_00 }, { id: checking.id, amount_cents: -6_00 }, { account: accounts(:hosting), amount_cents: 4_00 } ])

    assert_equal({ "Checking" => -6_00, "Interest" => 2_00, "Hosting" => 4_00 }, amounts(entry.reload))
    assert_includes entry.posting_ids, checking.id
    assert_not_includes entry.posting_ids, hosting.id
    assert_equal 6_00, accounts(:interest).balance(entry.date) + accounts(:hosting).balance(entry.date)
  end

  test "postings can be listed the way a form or JSON sends them, but only once each" do
    entry = record
    hosting, checking = entry.posting_ids
    assert edit(entry, postings: [ { "id" => hosting.to_s, "amount_cents" => 6_00 }, { "id" => checking, "amount_cents" => -7_00 }, { "id" => "", "account" => accounts(:interest), "amount_cents" => 75 }, { "id" => "", "account" => accounts(:interest), "amount_cents" => 25 } ])
    assert_equal [ hosting, checking ], entry.reload.posting_ids.first(2)

    assert_raises(ArgumentError) { edit(entry, postings: [ { id: hosting, amount_cents: 9_00 }, { id: hosting, amount_cents: 7_00 }, { id: checking } ]) }
    assert_equal 6_00, amounts(entry.reload)["Hosting"]
  end

  test "only one of several edits to the same version succeeds, even in the same instant" do
    freeze_time do
      entry = record
      stale = JournalEntry.find(entry.id).tap { it.postings.load }
      amounts = ->(cents) { entry.posting_ids.zip([ cents, -cents ]).map { |id, amount_cents| { id:, amount_cents: } } }
      assert edit(entry, postings: amounts[6_00])

      assert_raises(ActiveRecord::StaleObjectError) { edit(stale, version: 0, postings: amounts[7_00]) }
      assert_raises(ActiveRecord::StaleObjectError) { edit(stale, version: 0, voided: true) }
      assert stale.edit(version: 1, edited_by: "Grace", notes: "Read the current version")
      stale = JournalEntry.find(entry.id).tap { it.postings.load }
      assert edit(entry, postings: amounts[8_00])
      assert_raises(ActiveRecord::StaleObjectError) { stale.update!(postings_attributes: amounts[9_00], edited_by: "Grace") }
      assert_equal 8_00, amounts(entry.reload)["Hosting"]
    end
  end

  test "a refused edit changes nothing and leaves nothing behind for the next" do
    entry = record
    assert_not entry.edit(version: 0, edited_by: "Editor", description: "Refused", voided: true, postings: [ { id: entry.posting_ids.first, amount_cents: 9_00 } ])
    assert_match "balance", entry.errors.full_messages.to_sentence
    assert_no_difference(-> { Posting.count }) { assert entry.update(edited_by: "Editor", notes: "Checked") }

    entry.reload
    assert_equal [ "Hosting", "Checked", false, 1 ], entry.values_at(:description, :notes, :voided, :lock_version)
    assert_equal({ "Hosting" => 5_00, "Checking" => -5_00 }, amounts(entry))
  end

  test "an edited entry still balances, in its own book" do
    entry = record
    hosting, checking = entry.posting_ids

    assert_not edit(entry, postings: [])
    assert_not edit(entry, postings: [ { id: hosting }, { id: checking, amount_cents: -4_99 } ])
    assert_raises(ActiveRecord::InvalidForeignKey) do
      JournalEntry.transaction(requires_new: true) { edit(entry, postings: [ { id: hosting }, { id: checking, account: accounts(:rental_checking) } ]) }
    end
    assert_raises(ActiveRecord::ReadonlyAttributeError) { edit(entry, book: books(:rental)) }
    assert_equal({ "Hosting" => 5_00, "Checking" => -5_00 }, amounts(entry.reload))
  end

  test "every edit says who made it, however it's saved" do
    entry = record
    assert_not entry.update(description: "Unnamed")
    assert entry.update(description: "First", edited_by: "Grace")

    assert_not entry.update(description: "Second")
    assert_not JournalEntry.find(entry.id).update(description: "Second", edited_by: " ")
    assert entry.reload.update(description: "Second", edited_by: "Grace")
  end

  test "where an entry came from can't be edited" do
    entry = record(external_id: "1")

    { source: "Bayside", external_id: "2", source_record: "Other", recorded_by: "Grace", created_at: 1.year.ago }.each do |name, value|
      assert_raises(ActiveRecord::ReadonlyAttributeError) { edit(entry, name => value) }
    end
  end

  test "postings change only through their entry" do
    entry = record
    posting = entry.postings.first

    [
      -> { posting.update!(amount_cents: 6_00) },
      -> { posting.destroy! },
      -> { entry.postings.create!(account: accounts(:checking), amount_cents: 1) },
      -> { edit(entry, description: "Editing") && entry.postings.first.update!(amount_cents: 6_00) }
    ].each { |change| assert_raises(ActiveRecord::ReadOnlyRecord, &change) }
    assert_raises(ActiveRecord::InvalidForeignKey) { JournalEntry.transaction(requires_new: true) { entry.destroy! } }
    assert_equal({ "Hosting" => 5_00, "Checking" => -5_00 }, amounts(entry.reload))
  end

  test "a voided entry counts for nothing until it's brought back" do
    entry = record
    checking = -> { [ accounts(:checking).balance(entry.date), accounts(:checking).postings.unmatched.count, books(:studio).activity(entry.date..entry.date)[accounts(:checking)] ] }

    assert edit(entry, voided: true)
    assert_equal [ 0, 0, nil ], checking.call
    assert edit(entry, voided: false)
    assert_equal [ -5_00, 1, -5_00 ], checking.call
  end

  test "the database keeps an entry either voided or not" do
    record

    assert_database_refuses("CHECK constraint failed") { JournalEntry.connection.execute "UPDATE journal_entries SET voided = 2" }
  end

  test "an entry that was edited or voided is still recognized when it's recorded again" do
    changes = {
      amounts: ->(entry) { { postings: entry.posting_ids.zip([ 6_00, -6_00 ]).map { |id, amount_cents| { id:, amount_cents: } } } },
      date: ->(_) { { date: "2024-06-01" } },
      voided: ->(_) { { voided: true } }
    }
    changes.each do |name, change|
      with_id, with_record = [ { external_id: "TX-1" }, { external_id: nil } ].map { |details| { source_record: "#{name} #{details}", source: "#{name} #{details}", **details } }
      [ with_id, with_record ].each do |details|
        entry = recording(**details).tap { it.save! }
        assert edit(entry, **change[entry])

        assert_not recording(**details).valid?(:recording), "#{name} #{details}"
        assert_equal details[:external_id].nil?, recording(**details, distinct_from: JournalEntry.ids).valid?(:recording)
      end
    end
  end

  test "a source record that repeats is questioned only if its entry was edited" do
    entry = record
    assert recording(date: "2024-02-01").valid?(:recording)

    assert edit(entry, notes: "Checked")
    assert_not recording(date: "2024-02-01").valid?(:recording)
    assert recording(date: "2024-02-01", source: "Bayside").valid?(:recording)
  end

  test "a new entry has no editor, and an edit can't remove the only explanation" do
    assert_not recording(edited_by: "Editor").valid?

    entry = record(source: nil, source_record: nil, notes: "Annual depreciation")
    assert_not edit(entry, notes: "")
    assert edit(record(date: "2024-02-01", notes: "Checked"), notes: nil)
    assert edit(post("2024-03-01", checking: 1_00, hosting: -1_00), description: "No notes to begin with")
  end

  private
    def record(**) = recording(**).tap { it.save!(context: :recording) }

    def edit(entry, version: entry.reload.lock_version, edited_by: "Editor", **) = entry.edit(version:, edited_by:, **)

    def amounts(entry) = entry.postings.to_h { [ it.account.name, it.amount_cents ] }

    def recording(amounts: { hosting: 5_00, checking: -5_00 }, **attributes)
      books(:studio).journal_entries.new(date: "2024-01-01", description: "Hosting", source: "First Harbor", source_record: "HOST CO -5.00",
        recorded_by: "Test agent", postings_attributes: amounts.map { |name, amount_cents| { account: accounts(name), amount_cents: } }, **attributes)
    end

    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { JournalEntry.transaction(requires_new: true) { change.call } }
      assert_match message, error.message
    end
end
