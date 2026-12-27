# Every interface reads and writes through these, so each answer has one shape. A book is only ever found among the books given.
class Answers
  class Error < StandardError
    attr_reader :details

    def initialize(message, **details)
      super(message)
      @details = details
    end
  end

  ENTRY_TEXT = %i[ description notes source external_id source_record ]
  EDIT_TEXT = %i[ description notes ]
  POSTING_FIELDS = %i[ account_id debit credit description ]

  # option says how the interface writes an option's name in a message, such as --account-id.
  def initialize(books, option: :to_s.to_proc)
    @books, @option = books, option
  end

  def books
    { books: @books.order(:name).map { |book|
      entries = book.journal_entries.posted
      { **reference(book), entries: entries.count, first_entry: entries.minimum(:date), last_entry: entries.maximum(:date),
        sources: [ book.journal_entries, book.feed_entries ].flat_map { it.distinct.pluck(:source) }.compact.uniq.sort }
    } }
  end

  def accounts(book_id:, as_of: Date.today)
    book = find_book(book_id)
    balances = book.balances(as_of)

    respond book, as_of:, accounts: book.accounts.in_order_of(:kind, Account.kinds.keys).order(:name).map { |account|
      balance = money(balances.fetch(account, 0)) unless account.revenue? || account.expense?
      { **reference(account), kind: account.kind, category: account.category, balance: }.compact
    }
  end

  def entries(book_id:, from: nil, to: nil, account_id: nil, unmatched: false, unreconciled: false, reconciliation_id: nil, search: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book_id)
    entries = id ? book.journal_entries.where(id:) : book.journal_entries.posted
    entries = entries.where(date: from..to) if from || to
    entries = entries.search(search) if search

    raise Error.new("Give either #{option(:unreconciled)} or #{option(:reconciliation_id)}, not both") if unreconciled && reconciliation_id
    raise Error.new("entries #{option(:unmatched)} needs #{option(:account_id)}, because most accounts have no feed") if unmatched && !account_id && !reconciliation_id
    raise Error.new("entries #{option(:unreconciled)} needs #{option(:account_id)}, because most accounts have no statements") if unreconciled && !account_id

    reconciliation = find_reconciliation(book, reconciliation_id, account_id:) if reconciliation_id
    if account_id || reconciliation
      account = reconciliation&.account || (unmatched || unreconciled ? account_others_report_on(book, account_id) : find_account(book, account_id))

      postings = (reconciliation || account).postings
      postings = postings.unreconciled if unreconciled
      postings = postings.unmatched if unmatched
      entries = entries.where(id: postings.select(:journal_entry_id))
      amounts = account.posting_totals(entries, postings:)
      totals = { account: { **reference(account), kind: account.kind, **amounts.transform_values { money(it) } } }
    end

    totals[:reconciliation] = { id: reconciliation.id, version: reconciliation.lock_version } if reconciliation

    respond book, from:, to:, **totals.to_h, **paging(:matching_entries, entries, limit, offset),
      entries: page(entries, limit, offset).preload(postings: [ :account, :feed_entry ]).map { entry(it) }
  end

  def income_statement(book_id:, from:, to:)
    book = find_book(book_id)
    statement = book.income_statement(from..to)

    respond book, from:, to:,
      revenue: amounts(statement.revenue), total_revenue: money(statement.total_revenue),
      expenses: amounts(statement.expenses), total_expenses: money(statement.total_expenses),
      net_income: money(statement.net_income)
  end

  def balance_sheet(book_id:, as_of: Date.today)
    book = find_book(book_id)
    sheet = book.balance_sheet(as_of)

    respond book, as_of:,
      assets: amounts(sheet.assets), total_assets: money(sheet.total_assets),
      liabilities: amounts(sheet.liabilities), total_liabilities: money(sheet.total_liabilities),
      equity: amounts(sheet.equity), retained_earnings: money(sheet.retained_earnings),
      current_year_earnings: money(sheet.current_year_earnings), total_equity: money(sheet.total_equity),
      total_liabilities_and_equity: money(sheet.total_liabilities_and_equity)
  end

  def feed_entries(book_id:, from: nil, to: nil, account_id: nil, unmatched: false, search: nil, id: nil, metadata: false, limit: 50, offset: 0)
    book = find_book(book_id)
    entries = book.feed_entries
    entries = entries.unmatched if unmatched
    entries = entries.where(id:) if id
    entries = entries.where(date: from..to) if from || to
    entries = entries.search(search) if search

    if account_id
      account = find_account(book, account_id)
      entries = entries.where(account:)
      totals = { account: { **reference(account), kind: account.kind, **entries.totals.transform_values { money(it) } } }
    end

    respond book, from:, to:, **totals.to_h, **paging(:matching_entries, entries, limit, offset),
      feed_entries: page(entries, limit, offset).preload(:account, :posting).map { feed_entry(it, metadata:) }
  end

  # One transaction, so every figure describes the same moment.
  def reconciliations(book_id:, account_id: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book_id)

    Reconciliation.transaction do
      next outstanding(book, find_reconciliation(book, id, account_id:), limit, offset) if id

      found = book.reconciliations
      found = found.where(account: find_account(book, account_id)) if account_id
      respond book, **paging(:matching_reconciliations, found, limit, offset), reconciliations: page(found, limit, offset).preload(:account).map { reconciliation(it) }
    end
  end

  # The fields are as JSON gives them, except the date. The transaction takes SQLite's write lock before the
  # entry is compared with those already recorded, so two requests can't both record one transaction.
  def post(book_id:, user:, **fields)
    book = find_book(book_id)
    object(fields, "the entry", [ :date, *ENTRY_TEXT, :postings, :distinct_from ])
    ENTRY_TEXT.each { text(it, fields[it]) }
    raise Error.new("postings must be a list") unless fields[:postings].is_a?(Array)

    entry = book.journal_entries.new(**fields.except(:postings), recorded_by: user, distinct_from: ids(fields[:distinct_from]),
      postings_attributes: fields[:postings].map { posting_attributes(book, it) })
    JournalEntry.transaction do
      next respond(book, posted: entry(entry)) if entry.save(context: :recording)

      raise Error.new("Nothing was posted. #{entry.errors.full_messages.to_sentence}.", **conflicts(book, entry))
    end
  end

  # The transaction takes SQLite's write lock first, so a refusal shows what the edit ran into.
  def edit(book_id:, user:, **changes)
    book = find_book(book_id)
    object(changes, "the edit", [ :id, :version, :date, *EDIT_TEXT, :postings, :voided ])
    EDIT_TEXT.each { text(it, changes[it]) }
    id, version = changes.delete(:id), changes.delete(:version)
    raise Error.new("id and version must be whole numbers, as entries shows them") unless [ id, version ].all?(Integer)
    raise Error.new("voided must be true or false") unless changes.fetch(:voided, false).in?([ true, false ])
    raise Error.new("Say what to change: date, description, notes, postings or voided") if changes.empty?
    changes[:postings] = edited_postings(book, changes[:postings]) if changes.key?(:postings)

    JournalEntry.transaction do
      entry = book.journal_entries.find_by(id:) || raise(Error.new("No journal entry in this book has the id #{id}"))
      next respond(book, edited: entry(entry)) if entry.edit(version:, edited_by: user, **changes)

      raise Error.new("Nothing was changed. #{entry.errors.full_messages.to_sentence}.", entry: entry(entry))
    rescue ActiveRecord::StaleObjectError
      raise Error.new("Nothing was changed. The entry is at version #{entry.lock_version}, not #{version}.", entry: entry(entry),
        help: "It was edited after you read it, or your own edit already succeeded. If it still needs correcting, edit version #{entry.lock_version}.")
    rescue ActiveRecord::RecordNotFound
      raise Error.new("Nothing was changed. A posting's id must be one of this entry's. Leave the id out to add a posting.", entry: entry(entry))
    end
  end

  def find_book(id) = @books.find_by(id:) || raise(Error.new("No book has the id #{id}. books lists them"))

  def find_account(book, id)
    raise Error.new("account_id must be a whole number, as accounts shows it") unless id.is_a?(Integer)

    book.accounts.find_by(id:) || raise(Error.new("No account in this book has the id #{id}. accounts lists them"))
  end

  def find_reconciliation(book, id, account_id: nil)
    reconciliation = book.reconciliations.find_by(id:) || raise(Error.new("No reconciliation in this book has the id #{id}"))
    return reconciliation if account_id.nil? || account_id == reconciliation.account_id

    raise Error.new("Reconciliation #{id} is for account #{reconciliation.account_id}, #{reconciliation.account.name}")
  end

  def account_others_report_on(book, id)
    account = find_account(book, id)
    return account if account.externally_reported?

    raise Error.new("Account must be an asset or a liability, because that's what sources report on",
      accounts: book.accounts.externally_reported.order(:name).map { reference(it) })
  end

  def respond(book, **response)
    { book: { **reference(book), last_entry: book.journal_entries.posted.maximum(:date) }, currency: "USD", **response }
  end

  def entry(entry)
    { id: entry.id, version: entry.lock_version, voided: (true if entry.voided?), date: entry.date, description: entry.description, notes: entry.notes,
      **entry.slice(:source, :external_id, :source_record).symbolize_keys, edited_at: (entry.updated_at if entry.edited_by_id),
      postings: entry.postings.sort_by(&:id).map { posting(it) } }.compact
  end

  def feed_entry(entry, metadata: false)
    { id: entry.id, account_id: entry.account_id, account: entry.account.name, date: entry.date, description: entry.description,
      (entry.amount_cents.positive? ? :money_in : :money_out) => money(entry.amount_cents.abs),
      source: entry.source, external_id: entry.external_id, import_id: entry.import_id,
      posting_id: entry.posting_id, entry_id: entry.posting&.journal_entry_id, metadata: (entry.metadata if metadata) }.compact
  end

  def reconciliation(reconciliation)
    accepted = reconciliation.accepted_balance
    { id: reconciliation.id, version: reconciliation.lock_version, account_id: reconciliation.account_id, account: reconciliation.account.name, date: reconciliation.date, reported_balance: money(reconciliation.reported_balance_cents),
      source: reconciliation.source, recorded_by: reconciliation.recorded_by, recorded_at: reconciliation.created_at,
      changed_at: (reconciliation.updated_at if reconciliation.updated_at != reconciliation.created_at),
      postings: reconciliation.postings.count, accepted_balance: money(accepted), difference: money(reconciliation.difference(accepted:)),
      book_balance: money(reconciliation.account.balance(reconciliation.date)),
      outstanding: { postings: reconciliation.outstanding.count, total: money(reconciliation.outstanding_balance) } }.compact
  end

  def reference(record) = { id: record.id, name: record.name }

  def money(cents) = format("%.2f", cents / 100r)

  def cents(amount, **details)
    cents = amount[/\A\d{1,13}\.\d\d\z/]&.delete(".")&.to_i if amount.is_a?(String)
    raise Error.new("Amounts are positive text with two decimals, such as \"1250.00\"", **details) unless cents&.positive?

    cents
  end

  def ids(value)
    return Array(value) if value.nil? || (value.is_a?(Array) && value.all?(Integer))

    raise Error.new("distinct_from must be a list of entry ids")
  end

  def text(name, value)
    return value if value.nil? || (value.is_a?(String) && value.exclude?("\0"))

    raise Error.new("#{name.to_s.upcase_first} must be text, without null characters")
  end

  def object(value, name, fields = nil)
    raise Error.new("Expected #{name} to be a JSON object") unless value.is_a?(Hash)
    raise Error.new("Unknown field in #{name}: #{(value.keys - fields).first}", fields:) if fields && (value.keys - fields).any?

    value
  end

  private
    def option(name) = @option.call(name)

    def posting_attributes(book, fields)
      object(fields, "a posting", POSTING_FIELDS)
      raise Error.new("Each posting needs either a debit or a credit", posting: fields) unless fields.key?(:debit) ^ fields.key?(:credit)

      { account: find_account(book, fields[:account_id]), **fields.slice(:description).each_value { text("a posting's description", it) },
        amount_cents: fields.key?(:debit) ? cents(fields[:debit], posting: fields) : -cents(fields[:credit], posting: fields) }
    end

    def edited_postings(book, postings)
      raise Error.new("postings must be a list") unless postings.is_a?(Array)

      postings.map { |fields|
        attributes = posting_attributes(book, object(fields, "a posting", [ :id, *POSTING_FIELDS ]).except(:id))
        next attributes if fields[:id].nil?
        raise Error.new("A posting's id must be a whole number, as entries shows it", posting: fields) unless fields[:id].is_a?(Integer)

        { id: fields[:id], **attributes }
      }.tap { |kept| raise Error.new("Each posting's id can appear only once") if kept.filter_map { it[:id] }.uniq! }
    end

    # What the entry collided with, so the agent can compare them.
    def conflicts(book, entry)
      if entry.errors.of_kind?(:external_id, :taken)
        { recorded_as: entry(book.journal_entries.find_by!(entry.slice(:source, :external_id))),
          help: "To correct it, or to bring it back if it's voided, use edit" }
      elsif entry.errors.of_kind?(:base, :similar)
        similar = entry.similar_entries.order(:date, :id).preload(postings: [ :account, :feed_entry ]).to_a
        { similar_entries: similar.map { entry(it) },
          help: "If one of these is this transaction, it's already recorded, even if it was edited or voided since. Use edit if it needs correcting. " \
            "If all of them are different transactions, post again with distinct_from: #{similar.map(&:id).sort}" }
      else
        {}
      end
    end

    def paging(name, records, limit, offset)
      count, next_offset = records.count, offset + limit
      { name => count, next_offset: (next_offset if next_offset < count) }
    end

    def page(records, limit, offset) = records.order(:date, :id).limit(limit).offset(offset)

    def posting(posting)
      side = posting.amount_cents.negative? ? :credit : :debit
      { id: posting.id, account_id: posting.account_id, account: posting.account.name, side => money(posting.amount_cents.abs), description: posting.description,
        feed_entry_id: posting.feed_entry&.id, reconciliation_id: posting.reconciliation_id }.compact
    end

    def outstanding(book, reconciliation, limit, offset)
      postings = reconciliation.outstanding
      respond book, reconciliation: reconciliation(reconciliation), **paging(:matching_postings, postings, limit, offset),
        outstanding: postings.preload(:journal_entry, :reconciliation, :feed_entry, :account).order("journal_entries.date", :id).limit(limit).offset(offset).map { |posting|
          entry = posting.journal_entry
          { entry_id: entry.id, version: entry.lock_version, date: entry.date, description: entry.description, posting: posting(posting).except(:reconciliation_id),
            accepted_in: (posting.reconciliation.slice(:id, :date) if posting.reconciliation) }.compact
        }
    end

    def amounts(accounts)
      accounts.reject { |_, cents| cents.zero? }.sort_by { |account, cents| [ -cents, account.name ] }.map { |account, cents|
        { account_id: account.id, account: account.name, amount: money(cents) }
      }
    end
end
