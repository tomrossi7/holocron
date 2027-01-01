class Account < ApplicationRecord
  belongs_to :book
  # A voided entry's postings count, because it can be brought back.
  has_many :postings, dependent: :restrict_with_error
  has_many :feed_entries, dependent: :restrict_with_error
  has_many :reported_balances, dependent: :restrict_with_error

  enum :kind, %w[ asset liability equity revenue expense ].index_by(&:itself), validate: true
  attr_readonly :kind, :book_id

  # Banks, card companies and other outsiders report on these, so only these have feeds and reported balances.
  scope :externally_reported, -> { asset.or(liability) }

  normalizes :name, with: -> { it.squish }
  validates :name, presence: true, uniqueness: { scope: :book_id, case_sensitive: false,
    message: "is taken by another account in this book. Names that differ only in case or spacing are the same name" }

  # As the unique index compares them. SQLite folds the case of unaccented letters only.
  scope :named, ->(name) { where("lower(name) = lower(?)", name) }

  def balance(date = Date.today) = on_normal_side(postings.dated(..date).sum(:amount_cents))

  def posting_totals(entries, postings: self.postings)
    posted = postings.where(journal_entry: entries.posted)
    debits = posted.debits.sum(:amount_cents)
    credits = -posted.credits.sum(:amount_cents)
    { total_debits: debits, total_credits: credits, net_activity: on_normal_side(debits - credits) }
  end

  def externally_reported? = asset? || liability?

  # Assets and expenses normally hold debits; everything else normally holds credits.
  def on_normal_side(cents) = asset? || expense? ? cents : -cents
end
