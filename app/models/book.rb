class Book < ApplicationRecord
  has_many :accounts
  has_many :journal_entries
  has_many :postings
  has_many :feed_entries
  has_many :reported_balances, through: :accounts

  normalizes :name, with: -> { it.strip }
  validates :name, presence: true, uniqueness: true

  # Where each account stands at the end of a date.
  def balances(date) = activity(..date)

  # Each account's net change over a range of dates.
  def activity(dates)
    postings.dated(dates).group(:account).sum(:amount_cents).to_h do |account, cents|
      [ account, account.on_normal_side(cents) ]
    end
  end

  def income_statement(dates) = IncomeStatement.new(activity(dates))
  def balance_sheet(date) = BalanceSheet.new(self, date)
end
