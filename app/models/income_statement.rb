class IncomeStatement
  def initialize(book, dates)
    @activity = book.activity(dates)
  end

  def revenue = @activity.select { |account, _| account.revenue? }
  def expenses = @activity.select { |account, _| account.expense? }
  def net_income = revenue.values.sum - expenses.values.sum
end
