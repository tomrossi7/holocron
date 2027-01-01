# Every tool reads and writes through these, so each answer has one shape. A book is only ever found among the books given,
# and a journal entry or reported balance is recorded or edited as the user given, never one the assistant names.
class Answers
  class Error < StandardError
    attr_reader :details

    def initialize(message, **details)
      super(message)
      @details = details.compact
    end
  end

  ALREADY_MATCHED = "If that's this transaction, it's already recorded: use edit if it needs correcting. A second identical transaction needs " \
    "its own feed entry, which import adds when it's sent both rows. To match the feed entry to another posting, unmatch it first."

  IN_USE = "An account that's in use is part of the book's history, so it stays. If only its label is wrong, rename it. " \
    "Otherwise tell the person what uses it, and ask how they want it corrected."

  PROBLEMS = {
    repeated_id: "An earlier row has the same external_id. Send each transaction once.",
    changed: "This source's id is stored with a different date, amount or description. If the source corrected it, correct the stored one with edit_feed_entry, " \
      "unmatching it first if it's matched, then send this again. If what you sent is wrong, fix that.",
    identical: "It has no external_id and is exactly like a stored feed entry that its distinct_from names. Identical transactions are told apart only by counting them: " \
      "take those ids out, and import every row the source has for that date in one call.",
    similar: "The stored feed entries have the same date and amount, but a different description, source or external_id. If one of them is this transaction, it's already stored: " \
      "leave the row out of an import, or give post or match its id as feed_entry. If each is a different transaction, list their ids in the row's distinct_from, " \
      "which for post or match is the one inside feed_entry."
  }

  def initialize(books, user)
    @books, @user = books, user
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
      { **reference(account), kind: account.kind, balance: }.compact
    }
  end

  def entries(book_id:, from: nil, to: nil, account_id: nil, unmatched: false, search: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book_id)
    entries = id ? book.journal_entries.where(id:) : book.journal_entries.posted
    entries = entries.where(date: from..to) if from || to
    entries = entries.search(search) if search

    raise Error.new("unmatched needs account_id, because most accounts have no feed") if unmatched && !account_id

    if account_id
      account = unmatched ? account_others_report_on(book, account_id) : find_account(book, account_id)
      postings = unmatched ? account.postings.unmatched : account.postings
      entries = entries.where(id: postings.select(:journal_entry_id))
      amounts = account.posting_totals(entries, postings:)
      totals = { account: { **reference(account), kind: account.kind, **amounts.transform_values { money(it) } } }
    end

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
  def reported_balances(book_id:, account_id: nil, id: nil, limit: 50, offset: 0)
    book = find_book(book_id)

    ReportedBalance.transaction do
      found = book.reported_balances
      found = found.where(account: find_account(book, account_id)) if account_id
      found = found.where(id:) if id
      respond book, **paging(:matching_reported_balances, found, limit, offset),
        reported_balances: page(found, limit, offset).preload(:account).map { reported_balance(it) }
    end
  end

  # The transaction takes SQLite's write lock first, so an existing balance for that date is still there to show.
  def record_reported_balance(book_id:, account_id:, date:, reported_balance:, source:, notes: nil)
    book = find_book(book_id)

    ReportedBalance.transaction do
      reported = account_others_report_on(book, account_id).reported_balances.new(
        date:, balance_cents: cents(reported_balance, signed: true), source:, notes:, recorded_by: @user)
      raise Error.new("Nothing was recorded. #{reported.errors.full_messages.to_sentence}.", **date_taken(reported)) unless reported.save

      respond book, recorded: reported_balance(reported)
    end
  end

  def edit_reported_balance(book_id:, id:, version:, delete: false, **changes)
    book = find_book(book_id)
    raise Error.new("Send delete alone, or what to change: date, reported_balance, source or notes") unless delete ^ changes.any?
    changes[:balance_cents] = cents(changes.delete(:reported_balance), signed: true) if changes.key?(:reported_balance)

    ReportedBalance.transaction do
      reported = find_reported_balance(book, id)
      shown = reported_balance(reported)
      raise Error.new("Nothing was changed. The reported balance is at version #{reported.lock_version}, not #{version}.", reported_balance: shown,
        help: "It changed after you read it, or your own request already succeeded. If it still needs changing, send version #{reported.lock_version}.") unless reported.lock_version == version

      next respond(book, deleted: shown) if delete && reported.destroy!
      next respond(book, edited: reported_balance(reported)) if reported.update(changes)

      raise Error.new("Nothing was changed. #{reported.errors.full_messages.to_sentence}.", reported_balance: shown, **date_taken(reported))
    end
  end

  def import(book_id:, account_id:, source:, rows:)
    book = find_book(book_id)

    FeedEntry.transaction do
      import = FeedImport.new(account_others_report_on(book, account_id), source:, entries: rows.map { feed_attributes(it) })
      refuse_import(import, rows) unless import.save

      respond book, imported: { rows: rows.size, added: import.added.size, already_stored: import.already_stored_count, **import.totals.transform_values { money(it) } }
    end
  end

  # The transaction takes SQLite's write lock before the
  # entry is compared with those already recorded, so two requests can't both record one transaction.
  # The feed entry comes first, so a repeat is refused for being matched before anything else is compared.
  def post(book_id:, feed_entry: nil, **fields)
    book = find_book(book_id)

    JournalEntry.transaction do
      entry = book.journal_entries.new(**fields.except(:postings), recorded_by: @user, distinct_from: ids(fields[:distinct_from]),
        postings_attributes: fields[:postings].map { posting_attributes(book, it) })
      if feed_entry
        reported = reported_feed_entry(book, feed_entry)
        shown = stored(reported)
        raise Error.new("Nothing was posted. Feed entry #{reported.id} is already matched to posting #{reported.posting_id}.",
          feed_entry: shown, recorded_as: entry(reported.posting.journal_entry), help: ALREADY_MATCHED) if reported.posting
      end
      raise Error.new("Nothing was posted. #{entry.errors.full_messages.to_sentence}.", **conflicts(book, entry)) unless entry.save
      raise Error.new("Nothing was posted. #{reported.errors.full_messages.to_sentence}.", feed_entry: shown) unless reported.nil? || reported.match_in(entry)

      respond book, posted: entry(entry), **{ feed_entry: (feed_entry(reported) if reported) }.compact
    end
  end

  def match(book_id:, feed_entry:, posting_id:)
    book = find_book(book_id)

    FeedEntry.transaction do
      posting, reported = find_posting(book, posting_id), reported_feed_entry(book, feed_entry)
      shown = stored(reported)
      next respond(book, matched: feed_entry(reported)) if reported.match(posting)

      raise Error.new("Nothing was changed. #{reported.errors.full_messages.to_sentence}.", feed_entry: shown, entry: entry(posting.journal_entry),
        help: (ALREADY_MATCHED if reported.posting_id))
    end
  end

  def unmatch(book_id:, feed_entry_id:, posting_id:)
    book = find_book(book_id)

    FeedEntry.transaction do
      reported, posting = find_feed_entry(book, feed_entry_id), find_posting(book, posting_id)
      next respond(book, unmatched: feed_entry(reported)) if reported.unmatch(posting)

      raise Error.new("Nothing was changed. #{reported.errors.full_messages.to_sentence}.", feed_entry: feed_entry(reported))
    end
  end

  def edit_feed_entry(book_id:, id:, version:, delete: false, **changes)
    book = find_book(book_id)
    raise Error.new("Send delete alone, or what to change: date, description, money_in or money_out, external_id or metadata") unless delete ^ changes.any?
    changes = feed_attributes(changes) if changes.key?(:money_in) || changes.key?(:money_out)

    FeedEntry.transaction do
      reported = find_feed_entry(book, id)
      shown = feed_entry(reported, metadata: true)
      raise Error.new("Nothing was changed. The feed entry is at version #{reported.lock_version}, not #{version}.", feed_entry: shown,
        help: "It changed after you read it, or your own request already succeeded. If it still needs changing, send version #{reported.lock_version}.") unless reported.lock_version == version
      changes[:metadata] = reported.metadata.to_h.merge(changes[:metadata].stringify_keys) if changes[:metadata]
      next respond(book, (delete ? :deleted : :edited) => feed_entry(reported, metadata: true)) if delete ? reported.destroy : reported.update(changes)

      raise Error.new("Nothing was changed. #{reported.errors.full_messages.to_sentence}.", feed_entry: shown)
    end
  end

  # The transaction takes SQLite's write lock first, so the account that has a taken name is still there to show.
  def add_account(book_id:, name:, kind:)
    book = find_book(book_id)

    Account.transaction do
      account = book.accounts.new(name:, kind:)
      raise Error.new("Nothing was added. #{account.errors.full_messages.to_sentence}.", **name_taken(account)) unless account.save

      respond book, added: account(account), others_of_its_kind: book.accounts.where(kind:).excluding(account).order(:name).map { reference(it) }
    end
  end

  # The transaction takes SQLite's write lock first, so the account can't be deleted between being found and being renamed.
  def edit_account(book_id:, id:, name: nil, delete: false)
    book = find_book(book_id)
    raise Error.new("Send a new name, or delete: true, not both") unless delete ^ name

    Account.transaction do
      account = find_account(book, id)
      shown = account(account)

      if delete
        next respond(book, deleted: shown) if account.destroy

        raise Error.new("Nothing was deleted. #{account.errors.full_messages.to_sentence}.", account: shown, help: IN_USE,
          used_by: { postings: account.postings.count, feed_entries: account.feed_entries.count, reported_balances: account.reported_balances.count },
          voided_entries: book.journal_entries.where(voided: true, id: account.postings.select(:journal_entry_id)).ids.sort.presence)
      end
      next respond(book, renamed: { **shown, name: account.name, renamed_from: shown[:name] }) if account.update(name:)

      raise Error.new("Nothing was changed. #{account.errors.full_messages.to_sentence}.", account: shown, **name_taken(account))
    end
  end

  # The transaction takes SQLite's write lock first, so a refusal shows what the edit ran into.
  def edit(book_id:, **changes)
    book = find_book(book_id)
    id, version = changes.delete(:id), changes.delete(:version)
    raise Error.new("id and version must be whole numbers, as entries shows them") unless [ id, version ].all?(Integer)
    raise Error.new("Say what to change: date, description, notes, postings or voided") if changes.empty?

    JournalEntry.transaction do
      changes[:postings] = edited_postings(book, changes[:postings]) if changes.key?(:postings)
      entry = book.journal_entries.find_by(id:) || raise(Error.new("No journal entry in this book has the id #{id}"))
      next respond(book, edited: entry(entry)) if entry.edit(version:, edited_by: @user, **changes)

      raise Error.new("Nothing was changed. #{entry.errors.full_messages.to_sentence}.", entry: entry(entry))
    rescue ActiveRecord::StaleObjectError
      raise Error.new("Nothing was changed. The entry is at version #{entry.lock_version}, not #{version}.", entry: entry(entry),
        help: "It was edited after you read it, or your own edit already succeeded. If it still needs correcting, edit version #{entry.lock_version}.")
    rescue ActiveRecord::RecordNotFound
      raise Error.new("Nothing was changed. A posting's id must be one of this entry's. Leave the id out to add a posting.", entry: entry(entry))
    end
  end

  private
    def find_book(id) = @books.find_by(id:) || raise(Error.new("No book has the id #{id}. books lists them"))

    def find_account(book, id)
      raise Error.new("account_id must be a whole number, as accounts shows it") unless id.is_a?(Integer)

      book.accounts.find_by(id:) || raise(Error.new("No account in this book has the id #{id}. accounts lists them"))
    end

    def find_reported_balance(book, id)
      book.reported_balances.find_by(id:) || raise(Error.new("No reported balance in this book has the id #{id}"))
    end

    def find_feed_entry(book, id) = book.feed_entries.find_by(id:) || raise(Error.new("No feed entry in this book has the id #{id}"))

    def find_posting(book, id)
      book.postings.find_by(id:) || raise(Error.new("No posting in this book has the id #{id}. A posting's id isn't its entry's id"))
    end

    # A report means "find this or add it", and an import of one row decides which.
    def reported_feed_entry(book, given)
      return find_feed_entry(book, given[:id]) if given.keys == [ :id ]
      raise Error.new("feed_entry is either an id alone, or a report: account_id, source, date, description, and money_in or money_out") if given.key?(:id) || !given.key?(:account_id)

      row = given.except(:account_id, :source)
      import = FeedImport.new(account_others_report_on(book, given[:account_id]), source: given[:source], entries: [ feed_attributes(row) ])
      refuse_import(import, [ row ]) unless import.save
      found = import.added.presence || import.already_stored
      return found.sole if found.one?

      raise Error.new("Nothing was recorded. feed_entry fits #{found.size} stored feed entries.", feed_entries: found.map { feed_entry(it) },
        help: "Send the id of the one you mean as feed_entry. A second identical transaction needs its own feed entry, which import adds when it's sent both rows.")
    end

    # A refusal undoes a feed entry that the call added, so it shows only one that was already stored.
    def stored(feed_entry) = (feed_entry(feed_entry) unless feed_entry.previously_new_record?)

    def refuse_import(import, rows)
      raise Error.new("Nothing was recorded. problems lists each row that's wrong or doubtful, counted from 0.",
        help: PROBLEMS.slice(*import.problems.map(&:kind)).presence,
        problems: import.problems.sort_by(&:index).map { |problem|
          { row: problem.index, problem: problem.kind, message: problem.message, sent: rows[problem.index].except(:metadata),
            stored: problem.existing.map { feed_entry(it) }.presence }.compact
        })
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
      { id: entry.id, version: entry.lock_version, account_id: entry.account_id, account: entry.account.name, date: entry.date, description: entry.description,
        (entry.amount_cents.positive? ? :money_in : :money_out) => money(entry.amount_cents.abs),
        source: entry.source, external_id: entry.external_id,
        posting_id: entry.posting_id, entry_id: entry.posting&.journal_entry_id, metadata: (entry.metadata if metadata) }.compact
    end

    def reported_balance(reported)
      book_balance = reported.book_balance
      { id: reported.id, version: reported.lock_version, account_id: reported.account_id, account: reported.account.name, date: reported.date,
        reported_balance: money(reported.balance_cents), book_balance: money(book_balance), difference: money(reported.difference(book: book_balance)),
        source: reported.source, notes: reported.notes, recorded_at: reported.created_at,
        edited_at: (reported.updated_at if reported.updated_at != reported.created_at) }.compact
    end

    def date_taken(reported)
      return {} unless reported.errors.of_kind?(:date, :taken)

      { existing: reported_balance(reported.account.reported_balances.find_by!(date: reported.date)),
        help: "To correct or delete it, use edit_reported_balance." }
    end

    def reference(record) = { id: record.id, name: record.name }

    def account(account) = { **reference(account), kind: account.kind }

    def name_taken(account)
      return {} unless account.errors.of_kind?(:name, :taken)

      { taken_by: account(account.book.accounts.named(account.name).excluding(account).sole),
        help: "If that account is what you meant, use it. If it's something else, choose a name that tells the two apart." }
    end

    def money(cents) = format("%.2f", cents / 100r)

    def cents(amount, signed: false, **details)
      cents = amount[/\A-?\d{1,13}\.\d\d\z/]&.delete(".")&.to_i if amount.is_a?(String)
      return cents if cents && (signed || cents.positive?)

      raise Error.new("Amounts are #{"positive " unless signed}text with two decimals, such as \"1250.00\"", **details)
    end

    def ids(value)
      return Array(value) if value.nil? || (value.is_a?(Array) && value.all?(Integer))

      raise Error.new("distinct_from must be a list of entry ids")
    end

    def posting_attributes(book, fields)
      raise Error.new("Each posting needs either a debit or a credit", posting: fields) unless fields.key?(:debit) ^ fields.key?(:credit)

      { account: find_account(book, fields[:account_id]), **fields.slice(:description),
        amount_cents: fields.key?(:debit) ? cents(fields[:debit], posting: fields) : -cents(fields[:credit], posting: fields) }
    end

    def feed_attributes(fields)
      shown = fields.except(:metadata)
      raise Error.new("A feed entry has either money_in or money_out", feed_entry: shown) unless fields.key?(:money_in) ^ fields.key?(:money_out)

      { **fields.except(:money_in, :money_out),
        amount_cents: fields.key?(:money_in) ? cents(fields[:money_in], feed_entry: shown) : -cents(fields[:money_out], feed_entry: shown) }
    end

    def edited_postings(book, postings)
      postings.map { |fields|
        attributes = posting_attributes(book, fields.except(:id))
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
        feed_entry_id: posting.feed_entry&.id }.compact
    end

    def amounts(accounts)
      accounts.reject { |_, cents| cents.zero? }.sort_by { |account, cents| [ -cents, account.name ] }.map { |account, cents|
        { account_id: account.id, account: account.name, amount: money(cents) }
      }
    end
end
