class JournalEntry < ApplicationRecord
  belongs_to :book
  belongs_to :recorded_by, class_name: "User", optional: true
  belongs_to :edited_by, class_name: "User", optional: true
  has_many :postings, inverse_of: :journal_entry
  accepts_nested_attributes_for :postings, allow_destroy: true

  attr_readonly :book_id, :source, :external_id, :source_record, :recorded_by_id, :created_at

  normalizes :source, :external_id, with: -> { it.strip.presence }
  normalizes :source_record, :notes, with: -> { it.presence }

  validates :date, :description, presence: true
  validate :postings_balance
  # The :recording context skips validations scoped to :update.
  validate :reconciliations_still_hold, :matches_still_hold, if: :persisted?

  validates :edited_by, absence: true, on: :create

  with_options on: :update do
    validates :edited_by, presence: true
    validates :notes, presence: { message: "must explain an entry that has no source_record" }, if: :notes_was, unless: :source_record
    validate :every_edit_names_its_editor
  end

  # Ids of similar entries that whoever is recording this one says are different transactions.
  attribute :distinct_from, default: -> { [] }

  # Extra rules for entries recorded through an interface: save(context: :recording).
  with_options on: :recording do
    validates :recorded_by, presence: true
    validates :source, presence: true, if: -> { external_id || source_record }
    validates :notes, presence: { message: "must explain an entry that has no source_record" }, unless: :source_record
    validates :external_id, uniqueness: { scope: [ :book_id, :source ], message: "is already recorded for this source" }, allow_nil: true
    validate :similar_entries_are_distinct
  end

  scope :posted, -> { where(voided: false) }
  scope :search, ->(text) {
    pattern = "%#{sanitize_sql_like(text)}%"
    where(arel_table[:description].matches(pattern, "\\"))
      .or(where(arel_table[:notes].matches(pattern, "\\")))
      .or(where(id: Posting.search(text).select(:journal_entry_id)))
  }

  around_save :save_with_postings

  # Raises StaleObjectError unless version is the current one. Postings are the complete list:
  # those with an id are kept, and any left out are removed.
  def edit(version:, postings: nil, **changes)
    transaction do
      reload lock: true
      raise ActiveRecord::StaleObjectError.new(self, "edit") unless lock_version == version

      changes[:postings_attributes] = postings + left_out_of(postings) if postings
      update(changes)
    end
  ensure
    # Otherwise the next save would include what was refused.
    restore_attributes
    self.postings.reset
  end

  # Counts as a change even if it's the same user. So every edit has to say whose it is, and
  # Rails checks the version even when only postings change.
  def edited_by=(user)
    super
    edited_by_id_will_change!
  end

  def saving? = @saving

  # Entries that might record the same transaction, because they put the same amount in
  # the same account. Another source can date a payment a few days apart; one source won't.
  # An edit can change the date and amounts, so an edited entry is also known by its source record.
  def similar_entries
    entries = book.journal_entries
    same_amount = entries.where(date:).or(entries.where(date: (date - 5)..(date + 5)).where(self.class.arel_table[:source].is_distinct_from(source)))
      .where(id: postings.map { Posting.where(it.slice(:account_id, :amount_cents)) }.reduce(:or).select(:journal_entry_id))
    return same_amount unless source_record

    entries.where(id: same_amount).or(entries.where(source:, source_record:).where.not(edited_by: nil))
  end

  private
    def left_out_of(listed)
      ids = listed.filter_map { it.with_indifferent_access[:id].presence&.to_i }
      raise ArgumentError, "Each posting's id can appear only once" if ids.uniq!

      (posting_ids - ids).map { { id: it, _destroy: true } }
    end

    def postings_balance
      kept = postings.reject(&:marked_for_destruction?)
      errors.add(:postings, "must number at least two") if kept.size < 2
      errors.add(:postings, "must balance") unless kept.sum { it.amount_cents.to_i }.zero?
    end

    # Finds postings by entry, because attaching one doesn't change its entry's version, and not every one
    # has to be loaded.
    def reconciliations_still_hold
      Posting.where(journal_entry: self).where.associated(:reconciliation).preload(:reconciliation).each do |attached|
        reconciliation = attached.reconciliation
        errors.add(:base, "Posting #{attached.id} is in reconciliation #{reconciliation.id}, so keep its id, account and amount, or detach it first") if posting_altered?(attached.id)
        errors.add(:date, "can't be after #{reconciliation.date}, because posting #{attached.id} is in reconciliation #{reconciliation.id}. Detach it first") if date&.after?(reconciliation.date)
      end
    end

    def every_edit_names_its_editor
      errors.add(:edited_by, "must be given with each edit") if edited_by_id && !edited_by_id_changed?
    end

    # Finds matches by entry, because not every posting has to be loaded.
    def matches_still_hold
      FeedEntry.where(posting_id: Posting.where(journal_entry: self).select(:id)).each do |feed_entry|
        next unless posting_altered?(feed_entry.posting_id)

        errors.add(:base, "Posting #{feed_entry.posting_id} is matched to feed entry #{feed_entry.id}, so keep its id, account and amount, or unmatch it first")
      end
    end

    def posting_altered?(id)
      return true if voided?

      posting = postings.find { it.id == id }
      posting && (posting.marked_for_destruction? || posting.account_id_changed? || posting.amount_cents_changed?)
    end

    def save_with_postings
      @saving = true
      yield
    ensure
      @saving = false
    end

    def similar_entries_are_distinct
      return if errors.any?

      errors.add(:base, :similar, message: "Similar entries exist, so this may already be recorded") if (similar_entries.ids - distinct_from).any?
    end
end
