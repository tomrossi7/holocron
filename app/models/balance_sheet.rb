class BalanceSheet
  attr_reader :retained_earnings, :current_year_earnings

  # Books are never closed. Earnings from earlier calendar years are retained earnings.
  def initialize(book, date)
    @balances = book.balances(date)
    @retained_earnings = book.income_statement(...date.beginning_of_year).net_income
    @current_year_earnings = net_income_to_date - @retained_earnings
  end

  def assets = @balances.select { |account, _| account.asset? }
  def liabilities = @balances.select { |account, _| account.liability? }
  def equity = @balances.select { |account, _| account.equity? }

  def total_assets = assets.values.sum
  def total_liabilities = liabilities.values.sum
  def total_equity = equity.values.sum + retained_earnings + current_year_earnings
  def total_liabilities_and_equity = total_liabilities + total_equity

  private
    def net_income_to_date
      @balances.sum { |account, cents| account.revenue? ? cents : account.expense? ? -cents : 0 }
    end
end
