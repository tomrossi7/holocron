require "test_helper"

class AccountTest < ActiveSupport::TestCase
  test "an account's kind cannot change, because that would rewrite past statements" do
    assert_raises(ActiveRecord::ReadonlyAttributeError) { accounts(:hosting).update!(kind: :asset) }
  end

  test "an account cannot move to another book, because its reconciliations would go with it" do
    assert_raises(ActiveRecord::ReadonlyAttributeError) { accounts(:savings).update!(book: books(:rental)) }
  end

  test "a balance defaults to the computer's date, not the date in UTC" do
    original, ENV["TZ"] = ENV["TZ"], "Pacific/Kiritimati"
    post "2025-01-01", checking: 100_00, subscriptions: -100_00

    travel_to(Time.new(2025, 1, 1, 2)) { assert_equal 100_00, accounts(:checking).balance }
  ensure
    ENV["TZ"] = original
  end

  test "names that differ only by case or spacing are the same name" do
    assert_not Book.new(name: " Studio ").valid?
    [ " Checking ", "CHECKING", "processing  FEES" ].each do |name|
      assert_not books(:studio).accounts.new(name:, kind: :asset).valid?, name
    end
    assert_equal "Bank fees", books(:studio).accounts.create!(name: " Bank \t fees", kind: :expense).name
  end

  test "the database refuses a name that differs only by case" do
    assert_database_refuses("UNIQUE") { books(:studio).accounts.new(name: "CHECKING", kind: :asset).save!(validate: false) }
  end

  test "an account is deleted only while nothing uses it, even a voided entry" do
    edit post("2024-01-01", checking: 100_00, subscriptions: -100_00), voided: true
    FeedImport.new(accounts(:savings), source: "First Harbor", entries: [ { date: "2024-01-01", description: "Deposit", amount_cents: 100_00 } ]).save
    Reconciliation.new(account: accounts(:credit_card), date: "2024-01-31", reported_balance_cents: 0, source: "Statement", recorded_by: "Test agent").record

    %i[ checking savings credit_card ].each { assert_not accounts(it).destroy, it }
    assert accounts(:bank_loan).destroy
  end

  test "the database refuses to delete an account in use" do
    post "2024-01-01", checking: 100_00, subscriptions: -100_00

    assert_database_refuses("FOREIGN KEY") { accounts(:checking).delete }
  end
end
