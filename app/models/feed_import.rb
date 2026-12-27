# Adds what one source reported about one account, all of it or nothing.
class FeedImport
  Problem = Data.define(:index, :kind, :message, :existing) do
    def initialize(index:, kind:, message: nil, existing: []) = super
  end

  attr_reader :id, :source, :entries, :added, :already_stored, :problems

  def initialize(account, source:, entries:)
    @account = account
    @id = SecureRandom.uuid
    @source = FeedEntry.normalize_value_for(:source, source)
    @entries = entries.map { FeedEntry.new(**it, account:, source:, import_id: id) }
    @added, @already_stored, @problems = [], [], []
  end

  # SQLite allows one writer at a time, so nothing can be stored between the checks and the save.
  def save
    FeedEntry.transaction do
      @problems = invalid.presence || repeated_ids.presence || compare_with_stored
      @added = [] if problems.any?
      added.each(&:save!)
    end

    problems.none?
  end

  def already_stored_count = entries.size - added.size

  def totals
    money_in, money_out = entries.map(&:amount_cents).partition(&:positive?)
    { money_in: money_in.sum, money_out: -money_out.sum }
  end

  private
    def problem(kind, entry, **details)
      @indexes ||= entries.each_with_index.to_h
      Problem.new(index: @indexes[entry], kind:, **details)
    end

    def invalid
      entries.reject(&:valid?).map { problem(:invalid, it, message: it.errors.full_messages.to_sentence) }
    end

    def repeated_ids
      entries.select(&:external_id).group_by(&:external_id).values.flat_map { it.drop(1) }.map { problem(:repeated_id, it) }
    end

    def compare_with_stored
      stored = stored_entries
      with_id, without_id = stored.select { it.source == source }.partition(&:external_id)
      with_id, without_id = with_id.index_by(&:external_id), without_id.group_by { report(it) }

      identical = entries.select { it.external_id.nil? && it.distinct_from.any? }.index_with { |entry| without_id.fetch(report(entry), []).select { it.id.in?(entry.distinct_from) } }.compact_blank
      return identical.map { |entry, existing| problem(:identical, entry, existing:) } if identical.any?

      # Each stored entry accounts for one row, so identical transactions are counted, not merged.
      # Rows that answer the most questions go last, since the ones left over are new.
      recorded = entries.sort_by { it.distinct_from.size }.index_with { it.external_id ? with_id[it.external_id] : without_id[report(it)]&.shift }.compact
      # Identical transactions are only counted, so a row could be any of those stored.
      @already_stored = recorded.flat_map { |entry, existing| [ existing, *(without_id[report(entry)] unless entry.external_id) ] }.uniq
      changed = recorded.reject { |entry, existing| report(entry) == report(existing) }
      @added = entries - recorded.keys

      unmatched = (stored - recorded.except(*changed.keys).values).group_by { it.slice(:date, :amount_cents) }
      similar = added.index_with { |entry| unmatched.fetch(entry.slice(:date, :amount_cents), []).select { similar?(entry, it) } }.compact_blank

      changed.map { |entry, existing| problem(:changed, entry, existing: [ existing ]) } + similar.map { |entry, existing| problem(:similar, entry, existing:) }
    end

    def stored_entries
      feed = @account.feed_entries
      feed.where(date: entries.map(&:date).uniq).or(feed.where(source:, external_id: entries.filter_map(&:external_id))).order(:id).to_a
    end

    def report(entry) = entry.slice(:date, :amount_cents, :description)

    # Given the same date and amount. A source's own ids settle whether two of its transactions are the same.
    def similar?(entry, existing)
      entry.distinct_from.exclude?(existing.id) && !(existing.source == source && existing.external_id && entry.external_id)
    end
end
