class JournalEntry < ApplicationRecord
  belongs_to :book
  has_many :postings, inverse_of: :journal_entry
  accepts_nested_attributes_for :postings

  normalizes :source, :external_id, :recorded_by, with: -> { it.strip.presence }
  normalizes :source_record, with: -> { it.presence }

  validates :date, :description, presence: true
  validate :postings_balance

  # Ids of similar entries that whoever is recording this one says are different transactions.
  attribute :distinct_from, default: -> { [] }

  # Extra rules for entries recorded through an interface: save(context: :recording).
  with_options on: :recording do
    validates :recorded_by, presence: true
    validates :source, presence: true, if: -> { external_id || source_record }
    validates :notes, presence: { message: "must explain an entry that has no source_record" }, unless: :source_record
    validates :external_id, uniqueness: { scope: [ :book_id, :source ], conditions: -> { posted }, message: "is already recorded for this source" }, allow_nil: true
    validate :similar_entries_are_distinct
  end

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

  # Entries that might record the same transaction, because they put the same amount in
  # the same account. Another source can date a payment a few days apart; one source won't.
  def similar_entries
    entries = book.journal_entries.posted
    entries.where(date:).or(entries.where(date: (date - 5)..(date + 5)).where(self.class.arel_table[:source].is_distinct_from(source)))
      .where(id: postings.map { Posting.where(it.slice(:account_id, :amount_cents)) }.reduce(:or).select(:journal_entry_id))
  end

  private
    def postings_balance
      errors.add(:postings, "must number at least two") if postings.size < 2
      errors.add(:postings, "must balance") unless postings.sum { it.amount_cents.to_i }.zero?
    end

    def similar_entries_are_distinct
      return if errors.any?

      errors.add(:base, :similar, message: "Similar entries exist, so this may already be recorded") if (similar_entries.ids - distinct_from).any?
    end
end
