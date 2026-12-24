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

  test "the database refuses to change a feed entry" do
    entry = feed_entry.tap(&:save!)

    assert_database_refuses("feed entries never change") { entry.update!(description: "Changed") }
    assert_database_refuses("feed entries never change") { FeedEntry.update_all(amount_cents: 1) }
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
  end

  private
    def feed_entry(**attributes)
      FeedEntry.new(account: accounts(:checking), import_id: "1", date: "2024-01-02", description: "Coffee", amount_cents: -4_50, source: "First Harbor", **attributes)
    end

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
