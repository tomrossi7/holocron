# What Holocron tells an agent about the books, as data ready for JSON. Every interface answers with
# these, so each answer has one shape. A book is only ever found among the books given.
class Answers
  class Error < StandardError
    attr_reader :details

    def initialize(message, **details)
      super(message)
      @details = details
    end
  end

  # option says how the interface writes an option's name in a message, such as --account.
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

  def accounts(book:, as_of: Date.today)
    book = find_book(book)
    balances = book.balances(as_of)

    respond book, as_of:, accounts: book.accounts.in_order_of(:kind, Account.kinds.keys).order(:name).map { |account|
      balance = money(balances.fetch(account, 0)) unless account.revenue? || account.expense?
      { **reference(account), kind: account.kind, category: account.category, balance: }.compact
    }
  end

  def entries(book:, from: nil, to: nil, account: nil, unmatched: false, unreconciled: false, reconciliation: nil, search: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book)
    entries = id ? book.journal_entries.where(id:) : book.journal_entries.posted
    entries = entries.where(date: from..to) if from || to
    entries = entries.search(search) if search

    raise Error.new("Give either #{option(:unreconciled)} or #{option(:reconciliation)}, not both") if unreconciled && reconciliation
    raise Error.new("entries #{option(:unmatched)} needs #{option(:account)}, because most accounts have no feed") if unmatched && !account && !reconciliation
    raise Error.new("entries #{option(:unreconciled)} needs #{option(:account)}, because most accounts have no statements") if unreconciled && !account

    reconciliation = find_reconciliation(book, reconciliation, account:) if reconciliation
    if account || reconciliation
      account = reconciliation&.account || (unmatched || unreconciled ? account_others_report_on(book, account) : find(book.accounts, account))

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

  def income_statement(book:, from:, to:)
    book = find_book(book)
    statement = book.income_statement(from..to)

    respond book, from:, to:,
      revenue: amounts(statement.revenue), total_revenue: money(statement.total_revenue),
      expenses: amounts(statement.expenses), total_expenses: money(statement.total_expenses),
      net_income: money(statement.net_income)
  end

  def balance_sheet(book:, as_of: Date.today)
    book = find_book(book)
    sheet = book.balance_sheet(as_of)

    respond book, as_of:,
      assets: amounts(sheet.assets), total_assets: money(sheet.total_assets),
      liabilities: amounts(sheet.liabilities), total_liabilities: money(sheet.total_liabilities),
      equity: amounts(sheet.equity), retained_earnings: money(sheet.retained_earnings),
      current_year_earnings: money(sheet.current_year_earnings), total_equity: money(sheet.total_equity),
      total_liabilities_and_equity: money(sheet.total_liabilities_and_equity)
  end

  def feed_entries(book:, from: nil, to: nil, account: nil, unmatched: false, search: nil, id: nil, metadata: false, limit: 50, offset: 0)
    book = find_book(book)
    entries = book.feed_entries
    entries = entries.unmatched if unmatched
    entries = entries.where(id:) if id
    entries = entries.where(date: from..to) if from || to
    entries = entries.search(search) if search

    if account
      account = find(book.accounts, account)
      entries = entries.where(account:)
      totals = { account: { **reference(account), kind: account.kind, **entries.totals.transform_values { money(it) } } }
    end

    respond book, from:, to:, **totals.to_h, **paging(:matching_entries, entries, limit, offset),
      feed_entries: page(entries, limit, offset).preload(:account, :posting).map { feed_entry(it, metadata:) }
  end

  # One transaction, so every figure describes the same moment.
  def reconciliations(book:, account: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book)

    Reconciliation.transaction do
      next outstanding(book, find_reconciliation(book, id, account:), limit, offset) if id

      found = book.reconciliations
      found = found.where(account: find(book.accounts, account)) if account
      respond book, **paging(:matching_reconciliations, found, limit, offset), reconciliations: page(found, limit, offset).preload(:account).map { reconciliation(it) }
    end
  end

  def find_book(name_or_id) = find(@books, name_or_id)

  def find(records, name_or_id)
    records.find_by(name: name_or_id) ||
      (records.find_by(id: name_or_id) if name_or_id.match?(/\A\d+\z/)) ||
      raise(Error.new("No #{records.model_name.singular} matches #{name_or_id.inspect}", records.model_name.plural.to_sym => records.order(:name).pluck(:name)))
  end

  def find_reconciliation(book, id, account: nil)
    reconciliation = book.reconciliations.find_by(id:) || raise(Error.new("No reconciliation in this book has the id #{id}"))
    return reconciliation unless account && find(book.accounts, account) != reconciliation.account

    raise Error.new("Reconciliation #{id} is for #{reconciliation.account.name}")
  end

  def account_others_report_on(book, name_or_id)
    account = find(book.accounts, name_or_id)
    return account if account.externally_reported?

    raise Error.new("Account must be an asset or a liability, because that's what sources report on", accounts: book.accounts.externally_reported.order(:name).pluck(:name))
  end

  def respond(book, **response)
    { book: { **reference(book), last_entry: book.journal_entries.posted.maximum(:date) }, currency: "USD", **response }
  end

  def entry(entry)
    { id: entry.id, version: entry.lock_version, voided: (true if entry.voided?), date: entry.date, description: entry.description, notes: entry.notes,
      **entry.slice(:source, :external_id, :source_record, :recorded_by).symbolize_keys,
      edited_by: entry.edited_by, edited_at: (entry.updated_at if entry.edited_by),
      postings: entry.postings.sort_by(&:id).map { posting(it) } }.compact
  end

  def feed_entry(entry, metadata: false)
    { id: entry.id, account: entry.account.name, date: entry.date, description: entry.description,
      (entry.amount_cents.positive? ? :money_in : :money_out) => money(entry.amount_cents.abs),
      source: entry.source, external_id: entry.external_id, import_id: entry.import_id,
      posting_id: entry.posting_id, entry_id: entry.posting&.journal_entry_id, metadata: (entry.metadata if metadata) }.compact
  end

  def reconciliation(reconciliation)
    accepted = reconciliation.accepted_balance
    { id: reconciliation.id, version: reconciliation.lock_version, account: reconciliation.account.name, date: reconciliation.date, reported_balance: money(reconciliation.reported_balance_cents),
      source: reconciliation.source, recorded_by: reconciliation.recorded_by, recorded_at: reconciliation.created_at,
      changed_at: (reconciliation.updated_at if reconciliation.updated_at != reconciliation.created_at),
      postings: reconciliation.postings.count, accepted_balance: money(accepted), difference: money(reconciliation.difference(accepted:)),
      book_balance: money(reconciliation.account.balance(reconciliation.date)),
      outstanding: { postings: reconciliation.outstanding.count, total: money(reconciliation.outstanding_balance) } }.compact
  end

  def reference(record) = { id: record.id, name: record.name }

  def money(cents) = format("%.2f", cents / 100r)

  private
    def option(name) = @option.call(name)

    def paging(name, records, limit, offset)
      count, next_offset = records.count, offset + limit
      { name => count, next_offset: (next_offset if next_offset < count) }
    end

    def page(records, limit, offset) = records.order(:date, :id).limit(limit).offset(offset)

    def posting(posting)
      side = posting.amount_cents.negative? ? :credit : :debit
      { id: posting.id, account: posting.account.name, side => money(posting.amount_cents.abs), description: posting.description,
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
