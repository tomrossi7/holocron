# The balance reported for an account on a date. Its postings are the activity accepted as
# having cleared by then, on top of what earlier reconciliations accepted.
class Reconciliation < ApplicationRecord
  STATEMENT = %i[ date reported_balance_cents source ]

  DifferenceChange = Data.define(:reconciliation, :before, :after)

  belongs_to :account
  has_many :postings, dependent: :restrict_with_error

  attr_readonly :account_id, :recorded_by, :created_at

  normalizes :source, :recorded_by, with: -> { it.strip.presence }

  validates :source, :recorded_by, presence: true
  validates :date, presence: true, uniqueness: { scope: :account_id, message: "already has a reconciliation for this account" }
  validates :reported_balance_cents, numericality: { only_integer: true }
  validate :account_is_externally_reported, if: :account
  validate :postings_are_dated_in_time, if: -> { persisted? && date_changed? && date }

  def reconciled? = difference.zero?
  def difference(accepted: accepted_balance) = reported_balance_cents - accepted
  def accepted_balance = account.on_normal_side(accepted.sum(:amount_cents))

  # Everything accepted by this date, including by earlier reconciliations.
  def accepted = account.postings.where(reconciliation: account.reconciliations.where(date: ..date))

  # What the books hold by this date that wasn't accepted by it. Some may have been accepted later.
  def outstanding = account.postings.dated(..date).where.not(id: accepted)
  def outstanding_balance = account.on_normal_side(outstanding.sum(:amount_cents))

  def eligible = account.postings.dated(..date).where(reconciliation_id: nil)

  # The account's other reconciliations whose differences the last change moved, oldest first.
  def affected_differences = @affected_differences.to_a

  # Saves with the postings chosen, given as { id => the version of its entry }. Or, with all_except,
  # with every eligible posting but those ids. Nobody has chosen those one by one, so they have to agree.
  def record(postings: {}, all_except: nil)
    raise ArgumentError, "This reconciliation is already recorded" if persisted?
    raise ArgumentError, "Give postings or all_except, not both" if postings.any? && all_except

    transaction do
      next false unless valid? && (all_except ? excludable?(all_except) && agrees_without?(all_except) : attachable?(postings))

      chosen = all_except ? eligible.where.not(id: all_except) : eligible.where(id: postings.keys)
      count = all_except ? chosen.count : postings.size
      save!
      attach_all chosen, count
      affect_differences date.., own_balance
      true
    end
  end

  # Attaches postings given as record takes them, and detaches ids. Either all of it happens or none.
  # Like correct and remove, raises StaleObjectError unless version is the current one.
  def change_postings(version:, attach: {}, detach: [])
    at_version(version) do
      next false unless [ detachable?(detach), attachable?(attach) ].all?

      balance_was = own_balance
      detached = postings.where(id: detach).update_all(reconciliation_id: nil)
      attach_all eligible.where(id: attach.keys), attach.size
      next true if detached.zero? && attach.none?

      # Also advances the version.
      touch
      affect_differences date.., own_balance - balance_was
      true
    end
  end

  def correct(version:, **changes)
    changes.assert_valid_keys(*STATEMENT)

    at_version(version) do
      next false unless update(changes)

      if saved_change_to_date?
        was, now = saved_change_to_date
        now < was ? affect_differences(now...was, own_balance) : affect_differences(was...now, -own_balance)
      end
      true
    end
  end

  def remove(version:) = at_version(version) { destroy }

  private
    def at_version(version)
      @affected_differences = nil
      transaction do
        reload lock: true
        raise ActiveRecord::StaleObjectError.new(self, "change") unless lock_version == version

        errors.clear
        yield
      end
    ensure
      restore_attributes
    end

    # What this reconciliation accepted itself.
    def own_balance = account.on_normal_side(postings.sum(:amount_cents))

    # Accepting more here lowers the difference of each reconciliation that counts it.
    def affect_differences(dates, accepted)
      return if accepted.zero?

      @affected_differences = account.reconciliations.excluding(self).where(date: dates).order(:date).map do |other|
        after = other.difference
        DifferenceChange.new(reconciliation: other, before: after + accepted, after:)
      end
    end

    def account_is_externally_reported
      errors.add(:account, "must be an asset or a liability, because those have balances that others report") unless account.externally_reported?
    end

    def postings_are_dated_in_time
      latest = JournalEntry.where(id: postings.select(:journal_entry_id)).maximum(:date)
      errors.add(:date, "can't be before #{latest}, the date of a posting in this reconciliation. Detach it first") if latest&.after?(date)
    end

    def attachable?(versions)
      refuse(versions.keys) do |posting|
        obstacle(posting) || ("belongs to entry #{posting.journal_entry_id}, which is at version #{posting.journal_entry.lock_version}, not #{versions[posting.id]}" unless posting.journal_entry.lock_version == versions[posting.id])
      end
    end

    def excludable?(ids) = refuse(ids) { obstacle(it) }

    def detachable?(ids)
      refuse(ids) { "is in reconciliation #{it.reconciliation_id}, not this one" unless it.reconciliation_id.in?([ nil, id ]) }
    end

    # Takes a block that says what's wrong with a posting, if anything. True when nothing is refused.
    def refuse(ids)
      found = account.postings.where(id: ids).preload(:journal_entry).index_by(&:id)
      problems = ids.filter_map do |id|
        problem = found.key?(id) ? yield(found[id]) : "isn't one of this account's postings. A posting's id isn't its entry's id"
        "Posting #{id} #{problem}" if problem
      end
      problems.each { errors.add(:base, it) }.empty?
    end

    def obstacle(posting)
      if posting.reconciliation_id
        "is already in #{posting.reconciliation_id == id ? "this reconciliation" : "reconciliation #{posting.reconciliation_id}"}"
      elsif posting.journal_entry.voided?
        "belongs to a voided entry"
      elsif posting.journal_entry.date > date
        "is dated #{posting.journal_entry.date}, after the statement"
      end
    end

    def agrees_without?(ids)
      remaining = difference - account.on_normal_side(eligible.where.not(id: ids).sum(:amount_cents))
      errors.add(:base, :difference, message: "Accepting every other posting leaves a difference", cents: remaining) unless remaining.zero?
      remaining.zero?
    end

    # A posting is read-only outside its entry, so this goes around it. eligible carries the rules.
    def attach_all(chosen, count)
      attached = chosen.update_all(reconciliation_id: id)
      raise ActiveRecord::RecordNotSaved.new("Only #{attached} of #{count} postings could be attached", self) unless attached == count

      postings.reset
    end
end
