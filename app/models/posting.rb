# Debits are positive and credits are negative.
class Posting < ApplicationRecord
  belongs_to :journal_entry
  belongs_to :account
  belongs_to :book, default: -> { journal_entry&.book }
  belongs_to :reconciliation, optional: true
  has_one :feed_entry
  # Rails would silently undo a match to make another. FeedEntry#match doesn't.
  private :feed_entry=, :build_feed_entry, :create_feed_entry, :create_feed_entry!

  attr_readonly :journal_entry_id, :book_id, :reconciliation_id

  validates :amount_cents, numericality: { only_integer: true }
  # A Reconciliation attaches saved postings, because it checks the entry and its date.
  validates :reconciliation, absence: true, if: :new_record?

  scope :search, ->(text) { where(arel_table[:description].matches("%#{sanitize_sql_like(text)}%", "\\")) }
  scope :debits, -> { where(amount_cents: 0..) }
  scope :credits, -> { where(amount_cents: ...0) }
  scope :unmatched, -> { where.missing(:feed_entry).where(journal_entry: JournalEntry.posted) }
  scope :unreconciled, -> { where(reconciliation_id: nil, journal_entry: JournalEntry.posted) }
  scope :dated, ->(dates) { joins(:journal_entry).where(journal_entries: { voided: false, date: dates }) }

  # Saved only with its entry, which checks that the postings balance.
  def readonly? = super || !journal_entry&.saving?
end
