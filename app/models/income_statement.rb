class IncomeStatement
  def initialize(activity)
    @activity = activity
  end

  def revenue = @activity.select { |account, _| account.revenue? }
  def expenses = @activity.select { |account, _| account.expense? }

  def total_revenue = revenue.values.sum
  def total_expenses = expenses.values.sum
  def net_income = total_revenue - total_expenses
end
