require "test_helper"

# Expected figures were worked out by hand from the entries in setup.
class StatementsTest < ActiveSupport::TestCase
  setup do
    # Opening balances and funding
    post "2023-01-01", checking: 5_000_00, equipment: 12_000_00, credit_card: -800_00, opening_balances: -16_200_00
    post "2023-02-01", checking: 20_000_00, owner_capital: -20_000_00
    post "2023-03-01", checking: 30_000_00, bank_loan: -30_000_00
    # A payout net of fees, then a refund
    post "2023-04-15", checking: 9_700_00, processing_fees: 300_00, subscriptions: -10_000_00
    post "2023-05-10", subscriptions: 500_00, checking: -500_00
    # A credit card purchase, then a card payment
    post "2023-06-01", hosting: 1_200_00, credit_card: -1_200_00
    post "2023-07-01", credit_card: 1_500_00, checking: -1_500_00
    # Transfer, loan payment, owner draw, depreciation
    post "2023-08-01", savings: 10_000_00, checking: -10_000_00
    post "2023-09-01", bank_loan: 2_400_00, interest: 250_00, checking: -2_650_00
    post "2023-12-15", owner_draws: 3_000_00, checking: -3_000_00
    post "2023-12-31", depreciation: 2_400_00, accumulated_depreciation: -2_400_00

    post "2024-01-01", checking: 15_250_75, subscriptions: -15_250_75
    post "2024-03-01", hosting: 1_999_99, credit_card: -1_999_99
    # Part of the hosting bill belonged in processing fees
    post "2024-03-31", processing_fees: 99_99, hosting: -99_99
    post "2024-12-31", depreciation: 2_400_00, accumulated_depreciation: -2_400_00

    post "2025-01-15", checking: 1_000_00, subscriptions: -1_000_00
  end

  test "income statement covers only its date range" do
    first_year = books(:studio).income_statement(Date.new(2023, 1, 1)..Date.new(2023, 12, 31))
    assert_amounts({ subscriptions: 9_500_00 }, first_year.revenue)
    assert_amounts({ processing_fees: 300_00, hosting: 1_200_00, interest: 250_00, depreciation: 2_400_00 }, first_year.expenses)
    assert_equal 5_350_00, first_year.net_income

    second_year = books(:studio).income_statement(Date.new(2024, 1, 1)..Date.new(2024, 12, 31))
    assert_amounts({ subscriptions: 15_250_75 }, second_year.revenue)
    assert_amounts({ hosting: 1_900_00, processing_fees: 99_99, depreciation: 2_400_00 }, second_year.expenses)
    assert_equal 10_850_76, second_year.net_income

    assert_equal(-500_00, books(:studio).income_statement(Date.new(2023, 5, 1)..Date.new(2023, 5, 31)).net_income)
  end

  test "a balance sheet still balances if entries are posted while it is being read" do
    sheet = books(:studio).balance_sheet(Date.new(2024, 12, 31))
    post "2024-06-01", checking: 50_00, subscriptions: -50_00

    assert_equal sheet.total_assets, sheet.total_liabilities + sheet.total_equity
  end

  test "balance sheet at the end of the first year" do
    sheet = books(:studio).balance_sheet(Date.new(2023, 12, 31))

    assert_amounts({ checking: 47_050_00, savings: 10_000_00, equipment: 12_000_00, accumulated_depreciation: -2_400_00 }, sheet.assets)
    assert_amounts({ credit_card: 500_00, bank_loan: 27_600_00 }, sheet.liabilities)
    assert_amounts({ opening_balances: 16_200_00, owner_capital: 20_000_00, owner_draws: -3_000_00 }, sheet.equity)
    assert_equal [ 0, 5_350_00 ], [ sheet.retained_earnings, sheet.current_year_earnings ]
    assert_equal [ 66_650_00, 28_100_00, 38_550_00 ], [ sheet.total_assets, sheet.total_liabilities, sheet.total_equity ]
  end

  test "earnings become retained earnings when a new year starts" do
    year_end = books(:studio).balance_sheet(Date.new(2024, 12, 31))
    assert_equal [ 5_350_00, 10_850_76 ], [ year_end.retained_earnings, year_end.current_year_earnings ]
    assert_equal [ 79_500_75, 30_099_99, 49_400_76 ], [ year_end.total_assets, year_end.total_liabilities, year_end.total_equity ]

    january = books(:studio).balance_sheet(Date.new(2025, 1, 31))
    assert_equal [ 16_200_76, 1_000_00 ], [ january.retained_earnings, january.current_year_earnings ]
  end

  test "activity is the change over a period, while balances are where accounts stand" do
    assert_amounts({ checking: -2_650_00, bank_loan: -2_400_00, interest: 250_00 },
      books(:studio).activity(Date.new(2023, 9, 1)..Date.new(2023, 9, 30)))
    assert_equal 27_600_00, books(:studio).balances(Date.new(2023, 9, 30))[accounts(:bank_loan)]
  end

  test "account balances are historical and use the account's normal side" do
    assert_equal 55_000_00, accounts(:checking).balance(Date.new(2023, 3, 1))
    assert_equal 800_00, accounts(:credit_card).balance(Date.new(2023, 5, 31))
    assert_equal 2_499_99, accounts(:credit_card).balance(Date.new(2024, 12, 31))
  end

  test "one book's activity never appears in another's statements" do
    post "2023-06-01", book: books(:rental), rental_checking: 1_500_00, rent: -1_500_00

    assert_equal 66_650_00, books(:studio).balance_sheet(Date.new(2023, 12, 31)).total_assets
    assert_equal 1_500_00, books(:rental).balance_sheet(Date.new(2023, 12, 31)).total_assets
  end

  test "amounts in the tens of millions stay exact" do
    post "2025-02-01", checking: 98_765_432_10, owner_capital: -98_765_432_10
    post "2025-02-01", checking: 1, owner_capital: -1

    assert_equal 62_300_75 + 1_000_00 + 98_765_432_11, accounts(:checking).balance(Date.new(2025, 2, 1))
  end

  private
    def assert_amounts(expected, actual)
      assert_equal expected.transform_keys { accounts(it) }, actual
    end
end
