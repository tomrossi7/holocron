class JournalEntry < ApplicationRecord
  belongs_to :book
  has_many :postings, inverse_of: :journal_entry
  accepts_nested_attributes_for :postings

  validates :date, :description, presence: true
  validate :postings_balance

  scope :posted, -> { where(posted: true) }
  scope :search, ->(text) {
    pattern = "%#{sanitize_sql_like(text)}%"
    where(arel_table[:description].matches(pattern, "\\"))
      .or(where(arel_table[:notes].matches(pattern, "\\")))
      .or(where(id: Posting.search(text).select(:journal_entry_id)))
  }

  # Must follow has_many :postings, so the postings are saved first. The database
  # refuses to post an entry that doesn't balance, or to change one afterwards.
  after_create { update_column :posted, true }

  private
    def postings_balance
      errors.add(:postings, "must number at least two") if postings.size < 2
      errors.add(:postings, "must balance") unless postings.sum { it.amount_cents.to_i }.zero?
    end
end
