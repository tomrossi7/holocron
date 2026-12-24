require "optparse"

# The read-only interface behind bin/holocron, designed for AI agents.
class CommandLine
  # Also decides which options each command accepts. Those outside brackets are required.
  USAGE = {
    "books" => "",
    "accounts" => "--book BOOK [--as-of DATE]",
    "entries" => "--book BOOK [--from DATE] [--to DATE] [--account ACCOUNT] [--search TEXT] [--id ID] [--limit N] [--offset N]",
    "income-statement" => "--book BOOK --from DATE --to DATE",
    "balance-sheet" => "--book BOOK [--as-of DATE]"
  }

  HELP = <<~TEXT
    Holocron: read-only access to double-entry accounting books. Output is JSON.

    #{USAGE.map { |command, options| "  bin/holocron #{command} #{options}".rstrip }.join("\n")}

    books             Every book and the dates its entries cover. Start here.
    accounts          Every account, with balances for assets, liabilities and equity.
                      Revenue and expense accounts show no balance, because it would add
                      up every year since the book began. Use income-statement to get
                      their activity for a period.
    entries           Journal entries with all their postings, oldest first. With --account,
                      also gives that account's total debits, total credits and net activity
                      over every matching entry, not just this page. For a revenue or expense
                      account, give --from too, or the totals run from the book's first
                      entry. If next_offset isn't null, pass it as --offset for the next page.
    income-statement  Revenue, expenses and net income for a period, largest first.
    balance-sheet     Assets, liabilities, equity and their totals as of a date.
                      Both statements leave out accounts whose amount is zero.

    BOOK and ACCOUNT are an exact name or an id. Dates are YYYY-MM-DD and inclusive.
    --as-of defaults to today, and --limit to 50. The fiscal year is the calendar year.
    Every answer gives the book's last_entry: nothing after that date is recorded yet.
    --search looks in descriptions and notes, not account names. It ignores case, except
    in accented letters.
    Amounts are exact decimal strings, positive on an account's normal side: a loan owed
    is positive, and a negative amount runs the other way.
    Errors are JSON on stderr, with exit status 1.

    Example: bin/holocron income-statement --book "Example Co" --from 2025-01-01 --to 2025-12-31
  TEXT

  class Error < StandardError
    attr_reader :details

    def initialize(message, **details)
      super(message)
      @details = details
    end
  end

  def initialize(output: $stdout, errors: $stderr)
    @output, @errors = output, errors
  end

  # Returns the exit status.
  def run(arguments)
    @output.puts ActiveRecord::Base.while_preventing_writes { answer(*arguments) }
    0
  rescue Error => error
    @errors.puts({ error: error.message, **error.details }.to_json)
    1
  rescue ActiveRecord::ActiveRecordError => error
    @errors.puts({ error: "Can't read the database: #{error.message.lines.first.strip}", database: Book.connection_db_config.database,
      help: "To create Holocron's own database, run bin/setup --skip-server in #{Rails.root}" }.to_json)
    1
  end

  private
    def answer(command = "help", *arguments)
      return HELP if command.in?(%w[ help --help -h ])
      raise Error.new("Unknown command: #{command.inspect}", commands: USAGE.keys) unless USAGE.key?(command)

      @options = parse(command, arguments)
      return HELP if @options[:help]

      @book = find(Book, @options[:book]) if @options[:book]
      report(command).to_json
    end

    def report(command)
      case command
      when "books" then books
      when "accounts" then accounts
      when "entries" then entries
      when "income-statement" then income_statement
      when "balance-sheet" then balance_sheet
      end
    end

    def parse(command, arguments)
      usage = "bin/holocron #{command} #{USAGE[command]}".rstrip
      accepted = USAGE[command].scan(/--([a-z-]+)/).flatten.map(&:to_sym)
      required = USAGE[command].gsub(/\[.*?\]/, "").scan(/--([a-z-]+)/).flatten.map(&:to_sym)

      options = {}
      extra = option_parser.parse(arguments, into: options)
      return options if options[:help]

      raise Error.new("Unexpected argument: #{extra.first}", usage:) if extra.any?
      raise Error.new("#{command} doesn't accept --#{(options.keys - accepted).first}", usage:) if (options.keys - accepted).any?
      raise Error.new("#{command} needs #{(required - options.keys).map { "--#{it}" }.to_sentence}", usage:) if (required - options.keys).any?
      raise Error.new("--from is after --to", usage:) if options[:from] && options[:to] && options[:from] > options[:to]

      options
    rescue OptionParser::ParseError, ArgumentError => error
      raise Error.new(error.message.upcase_first, usage:)
    end

    def option_parser
      OptionParser.new do |parser|
        parser.on("-h", "--help")
        parser.on("--book BOOK")
        parser.on("--account ACCOUNT")
        parser.on("--search TEXT")
        parser.on("--id ID", /\A\d+\z/, &:to_i)
        parser.on("--as-of DATE") { date(it) }
        parser.on("--from DATE") { date(it) }
        parser.on("--to DATE") { date(it) }
        parser.on("--limit N", /\A[1-9]\d{0,8}\z/, &:to_i)
        parser.on("--offset N", /\A\d{1,9}\z/, &:to_i)
      end
    end

    def date(text)
      Date.strptime(text[/\A\d{4}-\d\d-\d\d\z/].to_s, "%F")
    rescue Date::Error
      raise OptionParser::InvalidArgument, "#{text} (use a real date as YYYY-MM-DD)"
    end

    def books
      { books: Book.order(:name).map { |book|
        entries = book.journal_entries.posted
        { **reference(book), entries: entries.count, first_entry: entries.minimum(:date), last_entry: entries.maximum(:date) }
      } }
    end

    def accounts
      balances = book.balances(as_of)

      respond as_of:, accounts: book.accounts.in_order_of(:kind, Account.kinds.keys).order(:name).map { |account|
        balance = money(balances.fetch(account, 0)) unless account.revenue? || account.expense?
        { **reference(account), kind: account.kind, category: account.category, balance: }.compact
      }
    end

    def entries
      entries = book.journal_entries.posted
      entries = entries.where(id: @options[:id]) if @options[:id]
      entries = entries.where(date: @options[:from]..@options[:to]) if @options[:from] || @options[:to]
      entries = entries.search(@options[:search]) if @options[:search]

      if @options[:account]
        account = find(book.accounts, @options[:account])
        entries = entries.where(id: account.postings.select(:journal_entry_id))
        postings = account.postings.where(journal_entry: entries)
        totals = { account: { **reference(account), kind: account.kind,
          total_debits: money(postings.debits.sum(:amount_cents)), total_credits: money(-postings.credits.sum(:amount_cents)),
          net_activity: money(account.on_normal_side(postings.sum(:amount_cents))) } }
      end

      matching = entries.count
      limit, offset = @options.fetch(:limit, 50), @options.fetch(:offset, 0)
      page = entries.order(:date, :id).limit(limit).offset(offset).preload(postings: :account)

      respond from: @options[:from], to: @options[:to], **totals.to_h,
        matching_entries: matching, next_offset: (offset + limit if offset + limit < matching),
        entries: page.map { |entry|
          { id: entry.id, date: entry.date, description: entry.description, notes: entry.notes,
            postings: entry.postings.sort_by(&:id).map { posting(it) } }.compact
        }
    end

    def posting(posting)
      side = posting.amount_cents.negative? ? :credit : :debit
      { account: posting.account.name, side => money(posting.amount_cents.abs), description: posting.description }.compact
    end

    def income_statement
      statement = book.income_statement(@options[:from]..@options[:to])

      respond from: @options[:from], to: @options[:to],
        revenue: amounts(statement.revenue), total_revenue: money(statement.total_revenue),
        expenses: amounts(statement.expenses), total_expenses: money(statement.total_expenses),
        net_income: money(statement.net_income)
    end

    def balance_sheet
      sheet = book.balance_sheet(as_of)

      respond as_of:,
        assets: amounts(sheet.assets), total_assets: money(sheet.total_assets),
        liabilities: amounts(sheet.liabilities), total_liabilities: money(sheet.total_liabilities),
        equity: amounts(sheet.equity), retained_earnings: money(sheet.retained_earnings),
        current_year_earnings: money(sheet.current_year_earnings), total_equity: money(sheet.total_equity),
        total_liabilities_and_equity: money(sheet.total_liabilities_and_equity)
    end

    def respond(**response)
      { book: { **reference(book), last_entry: book.journal_entries.posted.maximum(:date) }, currency: "USD", **response }
    end

    attr_reader :book

    def as_of = @options.fetch(:"as-of", Date.today)

    def find(records, name_or_id)
      records.find_by(name: name_or_id) ||
        (records.find_by(id: name_or_id) if name_or_id.match?(/\A\d+\z/)) ||
        raise(Error.new("No #{records.model_name.singular} matches #{name_or_id.inspect}", records.model_name.plural.to_sym => records.order(:name).pluck(:name)))
    end

    def reference(record) = { id: record.id, name: record.name }

    def amounts(accounts)
      accounts.reject { |_, cents| cents.zero? }.sort_by { |account, cents| [ -cents, account.name ] }.map { |account, cents|
        { account_id: account.id, account: account.name, amount: money(cents) }
      }
    end

    def money(cents) = format("%.2f", cents / 100r)
end
