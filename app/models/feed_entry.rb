# What an outside source reported about an account. The ledger never reads these.
class FeedEntry < ApplicationRecord
  belongs_to :account
  belongs_to :book, default: -> { account&.book }

  normalizes :source, :external_id, :description, with: -> { it.strip.presence }

  validates :date, :description, :source, :import_id, presence: true
  validates :amount_cents, numericality: { only_integer: true, other_than: 0 }
  validate :account_is_an_asset_or_liability, if: :account
  validate :metadata_is_an_object

  # Ids of stored entries that whoever is importing this one says are different transactions.
  attribute :distinct_from, default: -> { [] }

  # The same sign as a posting: money in is a debit, money out is a credit.
  scope :money_in, -> { where(amount_cents: 1..) }
  scope :money_out, -> { where(amount_cents: ...0) }
  scope :search, ->(text) { where(arel_table[:description].matches("%#{sanitize_sql_like(text)}%", "\\")) }

  private
    def account_is_an_asset_or_liability
      errors.add(:account, "must be an asset or a liability, because that's what sources report on") unless account.asset? || account.liability?
    end

    def metadata_is_an_object
      errors.add(:metadata, "must be a JSON object") unless metadata.nil? || metadata.is_a?(Hash)
    end
end
