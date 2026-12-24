# Debits are positive and credits are negative.
class Posting < ApplicationRecord
  belongs_to :journal_entry
  belongs_to :account
  belongs_to :book, default: -> { journal_entry&.book }

  validates :amount_cents, numericality: { only_integer: true }

  scope :search, ->(text) { where(arel_table[:description].matches("%#{sanitize_sql_like(text)}%", "\\")) }
  scope :debits, -> { where(amount_cents: 0..) }
  scope :credits, -> { where(amount_cents: ...0) }
  scope :dated, ->(dates) { joins(:journal_entry).where(journal_entries: { posted: true, date: dates }) }
end
