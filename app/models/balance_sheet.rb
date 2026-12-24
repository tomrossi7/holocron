class BalanceSheet
  def initialize(book, date)
    @book, @date = book, date
    @balances = book.balances(date)
  end

  def assets = @balances.select { |account, _| account.asset? }
  def liabilities = @balances.select { |account, _| account.liability? }
  def equity = @balances.select { |account, _| account.equity? }

  # Books are never closed. Earnings from earlier calendar years are retained earnings.
  def retained_earnings = @book.income_statement(...@date.beginning_of_year).net_income
  def current_year_earnings = @book.income_statement(@date.beginning_of_year..@date).net_income

  def total_assets = assets.values.sum
  def total_liabilities = liabilities.values.sum
  def total_equity = equity.values.sum + retained_earnings + current_year_earnings
end
