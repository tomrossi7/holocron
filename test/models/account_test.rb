require "test_helper"

class AccountTest < ActiveSupport::TestCase
  test "an account's kind cannot change, because that would rewrite past statements" do
    hosting = accounts(:hosting)

    assert_raises(ActiveRecord::ReadonlyAttributeError) { hosting.update!(kind: :asset) }
    [
      "UPDATE accounts SET kind = 'asset' WHERE id = #{hosting.id}",
      "UPDATE OR REPLACE accounts SET id = #{hosting.id} WHERE id = #{accounts(:savings).id}",
      "REPLACE INTO accounts (id, book_id, name, kind, created_at, updated_at) VALUES (#{hosting.id}, #{hosting.book_id}, 'Hosting', 'asset', '2024-01-01', '2024-01-01')"
    ].each do |change|
      assert_raises(ActiveRecord::StatementInvalid) { Account.transaction(requires_new: true) { Account.connection.execute change } }
    end
  end

  test "a balance defaults to the computer's date, not the date in UTC" do
    original, ENV["TZ"] = ENV["TZ"], "Pacific/Kiritimati"
    post "2025-01-01", checking: 100_00, subscriptions: -100_00

    travel_to(Time.new(2025, 1, 1, 2)) { assert_equal 100_00, accounts(:checking).balance }
  ensure
    ENV["TZ"] = original
  end

  test "names that differ only by surrounding spaces are the same name" do
    assert_not Book.new(name: " Studio ").valid?
    assert_not books(:studio).accounts.new(name: " Checking ", kind: :asset).valid?
  end

  test "an account with activity cannot be deleted" do
    post "2024-01-01", checking: 100_00, subscriptions: -100_00

    assert_raises(ActiveRecord::InvalidForeignKey) do
      Account.transaction(requires_new: true) { accounts(:checking).destroy! }
    end
  end
end
