class Account < ApplicationRecord
  belongs_to :book
  has_many :postings
  has_many :feed_entries
  has_many :reconciliations

  enum :kind, %w[ asset liability equity revenue expense ].index_by(&:itself), validate: true
  attr_readonly :kind

  # Banks, card companies and other outsiders report on these, so only these have feeds and reconciliations.
  scope :externally_reported, -> { asset.or(liability) }

  normalizes :name, with: -> { it.strip }
  validates :name, presence: true, uniqueness: { scope: :book_id }

  def balance(date = Date.today) = on_normal_side(postings.dated(..date).sum(:amount_cents))

  def externally_reported? = asset? || liability?

  # Assets and expenses normally hold debits; everything else normally holds credits.
  def on_normal_side(cents) = asset? || expense? ? cents : -cents
end
