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

  test "the database refuses to change anything about a feed entry except its match" do
    entry = feed_entry.tap(&:save!)

    [ *FeedEntry.column_names - [ "posting_id" ], "rowid" ].each do |column|
      assert_database_refuses("feed entries never change") { FeedEntry.connection.execute "UPDATE feed_entries SET #{column} = 999" }
    end
    assert_database_refuses("feed entries never change") { entry.update_columns(posting_id: spend(-9_00).id, amount_cents: -9_00) }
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

  test "only the same amount in the same account of a posted entry can be matched" do
    entry = feed_entry.tap(&:save!)
    draft_id = JournalEntry.insert!({ book_id: books(:studio).id, date: "2024-01-02", description: "Draft" }, returning: :id).first["id"]
    draft_posting_id = Posting.insert!({ book_id: books(:studio).id, journal_entry_id: draft_id, account_id: accounts(:checking).id, amount_cents: -4_50 }, returning: :id).first["id"]

    {
      "same account" => post("2024-01-02", savings: -4_50, hosting: 4_50).postings.first,
      "exactly the same amount" => spend(-4_51),
      "same direction" => spend(4_50),
      "Posting must be in the same account" => post("2024-01-02", book: books(:rental), rental_checking: -4_50, rent: 4_50).postings.first,
      "posted entry" => Posting.find(draft_posting_id)
    }.each do |message, posting|
      assert_not entry.match(posting)
      assert_match message, entry.errors.full_messages.to_sentence
      assert_database_refuses("a match needs") { entry.reload.update_column(:posting_id, posting.id) }
    end
    assert_database_refuses("a match needs") { entry.update_column(:posting_id, 0) }
  end

  test "a posting is matched only once, and taking it can't erase the feed entry that has it" do
    first, second = feed_entry.tap(&:save!), feed_entry.tap(&:save!)
    posting = spend(-4_50)
    assert first.match(posting)

    assert_not second.match(posting)
    assert_database_refuses("matched only once") { second.reload.update_column(:posting_id, posting.id) }
    assert_no_difference -> { FeedEntry.count } do
      assert_database_refuses("matched only once") { FeedEntry.connection.execute "UPDATE OR REPLACE feed_entries SET posting_id = #{posting.id} WHERE id = #{second.id}" }
    end
  end

  test "the database refuses a feed entry that's added already matched" do
    assert_database_refuses("start unmatched") { feed_entry(posting: spend(-4_50)).save! }
  end

  test "a match is replaced only by undoing it, and only by someone who knows what it is" do
    entry, wrong, right = feed_entry.tap(&:save!), spend(-4_50), spend(-4_50)
    stale, older = FeedEntry.find(entry.id), FeedEntry.find(entry.id)

    2.times { assert entry.match(wrong) }
    2.times { assert_not stale.match(right) }
    assert_equal [ "The feed entry is already matched to another posting" ], stale.errors.full_messages
    assert_not stale.update(posting: right)
    assert_database_refuses("undone before another") { older.update(posting: right) }
    2.times { assert entry.unmatch(wrong) }
    assert entry.match(right)
    2.times { assert_not FeedEntry.find(entry.id).unmatch(wrong) }
    assert_equal right, entry.reload.posting
  end

  test "a refused match can be followed by the right one" do
    entry = feed_entry.tap(&:save!)

    assert_not entry.match(spend(-4_51))
    assert_nil entry.posting
    assert entry.match(spend(-4_50))
  end

  test "undoing an import removes its matches and leaves the postings" do
    entry, posting = feed_entry.tap(&:save!), spend(-4_50)
    entry.match(posting)

    assert_empty accounts(:checking).postings.unmatched
    assert_no_difference(-> { Posting.count }) { FeedEntry.where(import_id: entry.import_id).delete_all }
    assert_equal [ posting ], accounts(:checking).postings.unmatched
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

    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { FeedEntry.transaction(requires_new: true) { change.call } }
      assert_match message, error.message
    end
end
