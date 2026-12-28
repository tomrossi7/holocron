require "test_helper"

class FeedEntryTest < ActiveSupport::TestCase
  test "only assets and liabilities have feed entries" do
    assert_equal %w[ asset liability ], Account.kinds.keys.select { feed_entry(account: Account.new(kind: it, book: books(:studio))).valid? }
  end

  test "an amount is whole cents and never zero" do
    [ 0, 10.5, nil ].each { assert_not feed_entry(amount_cents: it).valid? }
    [ 0, 10.5 ].each { |amount_cents| assert_database_refuses("CHECK constraint failed") { FeedEntry.connection.execute insert_sql(amount_cents:) } }
  end

  test "metadata is any JSON object" do
    metadata = { "line" => " 1,\"<Café>\" ", "nested" => { "list" => [ 1, nil, true ] }, "amount" => "12.10" }

    assert_equal metadata, feed_entry(metadata:).tap(&:save!).reload.metadata
    [ [ 1 ], "text", 1, false ].each { assert_not feed_entry(metadata: it).valid? }
  end

  test "a feed entry can be corrected, but not moved to another account, source or import" do
    entry = feed_entry.tap(&:save!)
    corrected = { date: Date.new(2024, 1, 3), description: "Tea", amount_cents: -9_00, external_id: "2", metadata: { "line" => "Tea" } }

    assert entry.update(corrected)
    assert_equal corrected, entry.reload.slice(*corrected.keys).symbolize_keys
    { account: accounts(:savings), source: "Bayside", import_id: "2", created_at: 1.year.ago }.each do |name, value|
      assert_raises(ActiveRecord::ReadonlyAttributeError) { entry.update!(name => value) }
    end
  end

  test "a corrected id can't be one its source already uses in that account" do
    feed_entry(external_id: "1").save!
    entry = feed_entry(external_id: "2").tap(&:save!)

    assert_not entry.update(external_id: " 1 ")
    assert_match "external_id is already stored for this source", entry.errors.full_messages.to_sentence
  end

  test "a matched feed entry is corrected or deleted only once it's unmatched, but its metadata can change" do
    entry, posting = feed_entry.tap(&:save!), spend(-4_50)
    assert entry.match(posting)
    assert entry.update(metadata: { "merchant" => "Bean Bar" })
    assert_not entry.update(metadata: { "merchant" => "Bean" }, date: entry.date + 1)

    [ -> { entry.update(description: "Tea") }, -> { entry.destroy } ].each do |change|
      assert_not change.call
      assert_equal [ "The feed entry is matched to posting #{posting.id}, so unmatch it first" ], entry.errors.full_messages
    end
    assert_equal "Coffee", entry.reload.description

    assert entry.unmatch(posting)
    assert entry.update(description: "Tea")
    assert entry.destroy
  end

  test "an entry recorded from a feed entry is matched on its one posting in that account for that amount" do
    entry = feed_entry.tap(&:save!)
    twice = books(:studio).journal_entries.create!(date: "2024-01-02", description: "Two coffees", recorded_by: users(:owner), postings_attributes: [
      { account: accounts(:checking), amount_cents: -4_50 }, { account: accounts(:checking), amount_cents: -4_50 }, { account: accounts(:hosting), amount_cents: 9_00 } ])
    wrong = [ { checking: -4_51, hosting: 4_51 }, { savings: -4_50, hosting: 4_50 }, { checking: 4_50, hosting: -4_50 } ].map { post("2024-01-02", **it) }
    [ *wrong, twice ].each do |journal_entry|
      assert_not entry.match_in(journal_entry)
      assert_match "exactly one posting", entry.errors.full_messages.to_sentence
    end

    split = post("2024-01-02", checking: -4_50, hosting: 3_00, interest: 1_50)
    assert entry.match_in(split)
    assert_equal split.postings.first, entry.reload.posting
  end

  test "the database keeps books separate and a source's ids unique" do
    feed_entry(external_id: "1").save!

    assert_raises(ActiveRecord::RecordNotUnique) { FeedEntry.transaction(requires_new: true) { feed_entry(external_id: "1").save! } }
    assert_raises(ActiveRecord::InvalidForeignKey) { FeedEntry.transaction(requires_new: true) { feed_entry(book: books(:rental)).save! } }
  end

  test "feed entries never affect the books" do
    post "2024-01-01", checking: 100_00, credit_card: -30_00, subscriptions: -70_00
    dates = Date.new(2024, 1, 1)..Date.new(2024, 12, 31)
    reports = -> {
      sheet, statement = books(:studio).balance_sheet(dates.end), books(:studio).income_statement(dates)
      [ books(:studio).balances(dates.end), sheet.total_assets, sheet.total_liabilities, sheet.total_equity, statement.revenue, statement.expenses ]
    }

    assert_no_changes(reports) do
      feed_entry(amount_cents: 100_00).save!
      feed_entry(account: accounts(:credit_card)).save!
    end

    entry, posting = feed_entry(amount_cents: 100_00).tap(&:save!), accounts(:checking).postings.sole
    assert_no_changes(reports) do
      assert entry.match(posting)
      assert entry.unmatch(posting)
    end
  end

  test "each account's posting matches that account's feed entry, whatever else is in the journal entry" do
    {
      split_expense: { checking: -50_00, hosting: 30_00, processing_fees: 20_00 },
      deposit_after_fees: { checking: 97_00, processing_fees: 3_00, subscriptions: -100_00 },
      transfer: { checking: -500_00, savings: 500_00 },
      card_purchase: { credit_card: -12_00, hosting: 12_00 },
      card_payment: { checking: -80_00, credit_card: 80_00 },
      mortgage: { checking: -1_800_00, bank_loan: 1_200_00, interest: 600_00 }
    }.each_value do |amounts|
      postings = post("2024-01-02", **amounts).postings.select { it.account.asset? || it.account.liability? }
      postings.each do |posting|
        entry = feed_entry(account: posting.account, amount_cents: posting.amount_cents, date: "2024-01-09").tap(&:save!)

        assert entry.match(posting), entry.errors.full_messages.to_sentence
        assert_equal entry, posting.reload.feed_entry
      end
    end
  end

  test "only the same amount in the same account can be matched" do
    entry = feed_entry.tap(&:save!)

    {
      "same account" => post("2024-01-02", savings: -4_50, hosting: 4_50).postings.first,
      "exactly the same amount" => spend(-4_51),
      "same direction" => spend(4_50),
      "Posting must be in the same account" => post("2024-01-02", book: books(:rental), rental_checking: -4_50, rent: 4_50).postings.first
    }.each do |message, posting|
      assert_not entry.match(posting)
      assert_match message, entry.errors.full_messages.to_sentence
      assert_database_refuses("FOREIGN KEY constraint failed") { entry.reload.update_column(:posting_id, posting.id) }
    end
  end

  test "a matched posting keeps its account and amount, and its entry isn't voided, until the match is undone" do
    entry, posting = feed_entry.tap(&:save!), spend(-4_50)
    journal_entry, other = posting.journal_entry, posting.journal_entry.postings.last
    journal_entry.postings.each(&:feed_entry)
    assert entry.match(posting)

    void = { voided: true }
    refused = [ void, { postings: [ { id: other.id }, { account: accounts(:checking), amount_cents: -4_50 } ] },
      { postings: [ { id: other.id }, { id: posting.id, account: accounts(:savings) } ] },
      { postings: [ { id: other.id, amount_cents: 5_00 }, { id: posting.id, amount_cents: -5_00 } ] } ]
    refused.each do |changes|
      assert_not edit(journal_entry, **changes)
      assert_match "matched to feed entry #{entry.id}", journal_entry.errors.full_messages.to_sentence
    end
    assert_database_refuses("FOREIGN KEY constraint failed") { Posting.where(id: posting.id).update_all(amount_cents: -5_00) }

    assert edit(journal_entry, date: "2024-01-05", postings: [ { id: other.id, account: accounts(:interest) }, { id: posting.id, description: "Card" } ])
    assert_equal posting, entry.reload.posting
    assert entry.unmatch(posting)
    assert edit(journal_entry, **void)
  end

  test "a voided entry can't be matched, even by someone who hasn't seen that it's voided" do
    entry, posting = feed_entry.tap(&:save!), spend(-4_50)
    assert_not posting.journal_entry.voided?
    assert edit(JournalEntry.find(posting.journal_entry_id), voided: true)

    assert_not entry.match(posting)
    assert_match "voided", entry.errors.full_messages.to_sentence
  end

  test "a posting is matched only once" do
    first, second = feed_entry.tap(&:save!), feed_entry.tap(&:save!)
    posting = spend(-4_50)
    assert first.match(posting)

    assert_not second.match(posting)
    assert_database_refuses("UNIQUE constraint failed") { second.reload.update_column(:posting_id, posting.id) }
  end

  test "a match is replaced only by undoing it, and only by someone who knows what it is" do
    entry, wrong, right = feed_entry.tap(&:save!), spend(-4_50), spend(-4_50)
    stale, older = FeedEntry.find(entry.id), FeedEntry.find(entry.id)

    2.times { assert entry.match(wrong) }
    2.times { assert_not stale.match(right) }
    assert_equal [ "The feed entry is already matched to another posting" ], stale.errors.full_messages
    assert_not stale.update(posting: right)
    assert_raises(ActiveRecord::StaleObjectError) { older.update(posting: right) }
    2.times { assert entry.unmatch(wrong) }
    assert entry.match(right)
    2.times { assert_not FeedEntry.find(entry.id).unmatch(wrong) }
    assert_equal right, entry.reload.posting
  end

  test "a match can't be replaced or undone from the posting's side" do
    entry, other, posting = feed_entry.tap(&:save!), feed_entry.tap(&:save!), spend(-4_50)
    outdated = Posting.find(posting.id)
    assert entry.match(posting)

    [ -> { outdated.feed_entry = other }, -> { outdated.feed_entry = nil }, -> { outdated.build_feed_entry }, -> { outdated.create_feed_entry }, -> { outdated.create_feed_entry! } ].each do |change|
      assert_raises(NoMethodError, &change)
    end
    assert posting.reload.feed_entry.unmatch(posting)
  end

  test "a match is checked against the posting as it is now" do
    entry, posting = feed_entry.tap(&:save!), spend(-4_50)
    other = posting.journal_entry.postings.last
    assert edit(JournalEntry.find(posting.journal_entry_id), postings: [ { id: posting.id, amount_cents: -5_00 }, { id: other.id, amount_cents: 5_00 } ])

    assert_not entry.match(posting)
    assert_match "same amount", entry.errors.full_messages.to_sentence
  end

  test "a refused match can be followed by the right one" do
    entry = feed_entry.tap(&:save!)

    assert_not entry.match(spend(-4_51))
    assert_nil entry.posting
    assert entry.match(spend(-4_50))
  end

  test "an entry is protected by every match, whichever postings are loaded" do
    amounts = { checking: -50_00, hosting: 50_00, savings: 100_00, subscriptions: -100_00 }
    split = books(:studio).journal_entries.create!(date: "2024-01-10", description: "Split", recorded_by: users(:owner),
      postings_attributes: amounts.map { |account, amount_cents| { account: accounts(account), amount_cents: } })
    matched = feed_entry(date: "2024-01-10", amount_cents: -50_00)
    assert matched.match(split.postings.find { it.account == accounts(:checking) })
    partial = -> { JournalEntry.eager_load(:postings).where(postings: { account: accounts(:savings, :subscriptions) }).find(split.id) }

    assert_equal 2, partial.call.postings.size
    [ partial.call, JournalEntry.find(split.id) ].each do |entry|
      assert_not entry.update(edited_by: users(:owner), voided: true)
      assert_match "matched to feed entry #{matched.id}", entry.errors.full_messages.to_sentence
    end
    assert partial.call.update(edited_by: users(:owner), notes: "Checked")
    assert matched.unmatch(matched.posting)
    assert partial.call.update(edited_by: users(:owner), voided: true)
  end

  private
    def feed_entry(**attributes)
      FeedEntry.new(account: accounts(:checking), import_id: "1", date: "2024-01-02", description: "Coffee", amount_cents: -4_50, source: "First Harbor", **attributes)
    end

    def spend(amount_cents) = post("2024-01-02", checking: amount_cents, hosting: -amount_cents).postings.first

    def insert_sql(amount_cents:)
      <<~SQL
        INSERT INTO feed_entries (book_id, account_id, import_id, date, description, amount_cents, source, created_at)
        VALUES (#{books(:studio).id}, #{accounts(:checking).id}, '1', '2024-01-02', 'Coffee', #{amount_cents}, 'First Harbor', '2024-01-02')
      SQL
    end
end
