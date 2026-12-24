require "test_helper"

class AccountTest < ActiveSupport::TestCase
  test "an account's kind cannot change, because that would rewrite past statements" do
    assert_raises(ActiveRecord::ReadonlyAttributeError) { accounts(:hosting).update!(kind: :asset) }
  end

  test "an account with activity cannot be deleted" do
    post "2024-01-01", checking: 100_00, subscriptions: -100_00

    assert_raises(ActiveRecord::InvalidForeignKey) do
      Account.transaction(requires_new: true) { accounts(:checking).destroy! }
    end
  end
end
