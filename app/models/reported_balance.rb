# The balance an outside source reported for an account on a date.
# The ledger never reads these; the books' balance and difference are worked out when asked.
class ReportedBalance < ApplicationRecord
  belongs_to :account
  belongs_to :recorded_by, class_name: "User"

  attr_readonly :account_id, :recorded_by_id, :created_at

  normalizes :source, with: -> { it.strip.presence }
  normalizes :notes, with: -> { it.presence }

  validates :source, presence: true
  validates :date, presence: true, uniqueness: { scope: :account_id, message: "already has a reported balance for this account" }
  validates :balance_cents, numericality: { only_integer: true }
  validate :account_is_externally_reported, if: :account

  def book_balance = account.balance(date)
  def difference(book: book_balance) = balance_cents - book

  private
    def account_is_externally_reported
      errors.add(:account, "must be an asset or a liability, because those have balances that others report") unless account.externally_reported?
    end
end
