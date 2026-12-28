# What an outside source reported about an account. The ledger never reads these.
class FeedEntry < ApplicationRecord
  belongs_to :account
  belongs_to :book, default: -> { account&.book }
  belongs_to :posting, optional: true

  attr_readonly :book_id, :account_id, :import_id, :source, :created_at

  normalizes :source, :external_id, :description, with: -> { it.strip.presence }

  validates :date, :description, :source, :import_id, presence: true
  validates :amount_cents, numericality: { only_integer: true, other_than: 0 }
  validate :account_is_externally_reported, if: :account
  validate :metadata_is_an_object
  # Only on update: an import compares ids itself, to tell a repeat from a change.
  validates :external_id, uniqueness: { scope: [ :account_id, :source ], message: "is already stored for this source" }, allow_nil: true, on: :update
  validate :unmatched_first, on: :update, if: -> { changed.excluding("posting_id", "metadata").any? }
  before_destroy do
    errors.clear
    throw :abort if unmatched_first
  end

  validates :posting_id, uniqueness: { message: "is already matched to another feed entry" }, allow_nil: true
  validate :posting_is_the_same_activity, if: :posting
  validate :match_is_undone_before_another, if: :posting

  # Ids of stored entries that whoever is importing this one says are different transactions.
  attribute :distinct_from, default: -> { [] }

  # The same sign as a posting: money in is a debit, money out is a credit.
  scope :money_in, -> { where(amount_cents: 1..) }
  scope :money_out, -> { where(amount_cents: ...0) }
  scope :unmatched, -> { where(posting_id: nil) }
  scope :search, ->(text) { where(arel_table[:description].matches("%#{sanitize_sql_like(text)}%", "\\")) }

  def self.totals
    { money_in: money_in.sum(:amount_cents), money_out: -money_out.sum(:amount_cents) }
  end

  # Records that a posting is how the books account for this. Repeating a match changes nothing.
  def match(posting) = with_lock { update(posting: posting.reload) }.tap { |matched| restore_attributes unless matched }

  # Matches the one posting of an entry that records this.
  def match_in(journal_entry)
    postings = journal_entry.postings.select { it.account_id == account_id && it.amount_cents == amount_cents }
    return match(postings.sole) if postings.one?

    errors.clear
    errors.add(:base, "The entry must have exactly one posting in the feed entry's account for exactly its amount, in the same direction")
    false
  end

  # Takes the posting this should be matched to, so nobody undoes a match they haven't seen.
  def unmatch(posting)
    with_lock do
      next update(posting: nil) if posting_id.in?([ nil, posting.id ])

      errors.clear
      errors.add(:base, "The feed entry is matched to another posting")
      false
    end
  end

  private
    def account_is_externally_reported
      errors.add(:account, "must be an asset or a liability, because that's what sources report on") unless account.externally_reported?
    end

    def posting_is_the_same_activity
      errors.add(:posting, "must be in the same account") unless posting.account_id == account_id
      errors.add(:posting, "must have exactly the same amount, in the same direction") unless posting.amount_cents == amount_cents
      errors.add(:posting, "must not belong to a voided entry") unless JournalEntry.posted.exists?(posting.journal_entry_id)
    end

    def match_is_undone_before_another
      errors.add(:base, "The feed entry is already matched to another posting") if posting_id_in_database && posting_id_changed?
    end

    def unmatched_first
      errors.add(:base, "The feed entry is matched to posting #{posting_id_in_database}, so unmatch it first") if posting_id_in_database
    end

    def metadata_is_an_object
      errors.add(:metadata, "must be a JSON object") unless metadata.nil? || metadata.is_a?(Hash)
    end
end
