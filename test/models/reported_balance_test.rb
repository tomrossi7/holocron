require "test_helper"

class ReportedBalanceTest < ActiveSupport::TestCase
  test "book_balance and difference reflect the books through the date, excluding later and voided entries" do
    post "2024-01-02", checking: 500_00, opening_balances: -500_00
    check = post("2024-01-30", checking: -75_00, hosting: 75_00)
    edit post("2024-01-15", checking: -20_00, hosting: 20_00), voided: true
    post "2024-02-01", checking: -10_00, hosting: 10_00

    january = reported_balance(balance_cents: 500_00, notes: "Check #104 for $75.00 (entry #{check.id})").tap(&:save!)
    assert_equal [ 425_00, 75_00 ], [ january.book_balance, january.difference ]

    assert edit(check, postings: [
      { id: check.postings.first.id, amount_cents: -100_00 },
      { id: check.postings.last.id, amount_cents: 100_00 }
    ])
    assert_equal [ 400_00, 100_00 ], [ january.book_balance, january.difference ]
  end

  test "a liability is reported as what's owed, and a reported balance can be zero or negative" do
    post "2024-01-02", credit_card: -60_00, hosting: 60_00
    post "2024-01-03", credit_card: 85_00, checking: -85_00

    owed = reported_balance(account: accounts(:credit_card), date: "2024-01-02", balance_cents: 60_00).tap(&:save!)
    overpaid = reported_balance(account: accounts(:credit_card), date: "2024-01-31", balance_cents: -25_00).tap(&:save!)
    zero = reported_balance(account: accounts(:savings), balance_cents: 0).tap(&:save!)

    assert_equal [ 0, 0, 0 ], [ owed, overpaid, zero ].map(&:difference)
  end

  test "only assets and liabilities can have a reported balance" do
    assert_equal %w[ asset liability ], Account.kinds.keys.select { reported_balance(account: Account.new(kind: it, book: books(:studio))).valid? }
  end

  test "an account has at most one reported balance per date, in whole cents, with a recorder" do
    reported_balance.save!

    assert_not reported_balance.valid?
    assert_not reported_balance(date: "2024-02-29", balance_cents: 10.5).valid?
    assert_not reported_balance(date: "2024-02-29", recorded_by: nil).valid?

    assert_database_refuses("UNIQUE constraint failed") { reported_balance.save!(validate: false) }
    assert_database_refuses("CHECK constraint failed") { ReportedBalance.connection.execute("UPDATE reported_balances SET balance_cents = 10.5") }
    assert_database_refuses("NOT NULL constraint failed") { reported_balance(date: "2024-02-29", recorded_by: nil).save!(validate: false) }
  end

  test "the account and who recorded it cannot change" do
    january = reported_balance.tap(&:save!)

    assert_raises(ActiveRecord::ReadonlyAttributeError) { january.update!(account: accounts(:savings)) }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { january.update!(recorded_by: users(:bookkeeper)) }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { january.update!(created_at: 1.year.ago) }
  end

  test "source is trimmed and required, and blank notes are stored as nil" do
    assert_not reported_balance(source: "  ").valid?

    january = reported_balance(source: " First Harbor ", notes: "   ").tap(&:save!)
    assert_equal [ "First Harbor", nil ], [ january.source, january.notes ]
  end

  private
    def reported_balance(**attributes)
      ReportedBalance.new(account: accounts(:checking), date: "2024-01-31", balance_cents: 0,
        source: "First Harbor statement", recorded_by: users(:owner), **attributes)
    end
end
