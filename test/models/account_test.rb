require "test_helper"

class AccountTest < ActiveSupport::TestCase
  test "an account's kind cannot change, because that would rewrite past statements" do
    assert_raises(ActiveRecord::ReadonlyAttributeError) { accounts(:hosting).update!(kind: :asset) }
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
