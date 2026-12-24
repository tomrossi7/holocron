require "test_helper"
require "open3"

class CommandLineTest < ActiveSupport::TestCase
  setup do
    post "2023-12-31", checking: 50_000_00, owner_capital: -50_000_00
    post "2024-01-10", checking: 9_700_00, processing_fees: 300_00, subscriptions: -10_000_00
    post "2024-02-10", hosting: 1_200_05, credit_card: -1_200_05
    post "2024-03-10", hosting: 800_00, checking: -800_00
    post "2024-04-10", checking: 100_00, hosting: -100_00
    post "2025-01-10", hosting: 7_00, checking: -7_00
  end

  test "books lists each book with the dates it covers" do
    assert_equal [
      { "id" => books(:rental).id, "name" => "Rental", "entries" => 0, "first_entry" => nil, "last_entry" => nil },
      { "id" => books(:studio).id, "name" => "Studio", "entries" => 6, "first_entry" => "2023-12-31", "last_entry" => "2025-01-10" }
    ], holocron("books")["books"]
  end

  test "accounts gives balances as of a date, except for revenue and expenses" do
    response = holocron("accounts", "--book", "Studio", "--as-of", "2024-03-31")
    accounts = response["accounts"].index_by { it["name"] }

    assert_equal [ "USD", "2024-03-31" ], response.values_at("currency", "as_of")
    assert_equal "2025-01-10", response["book"]["last_entry"]
    assert_equal [ "58900.00", "1200.05", "0.00" ], accounts.values_at("Checking", "Credit card", "Savings").pluck("balance")
    assert_not accounts["Hosting"].key?("balance")
    assert_not accounts["Subscriptions"].key?("balance")
  end

  test "income statement lists the largest amounts first" do
    response = holocron("income-statement", "--book", "Studio", "--from", "2024-01-01", "--to", "2024-12-31")

    assert_equal [ [ "Subscriptions", "10000.00" ] ], response["revenue"].map { it.values_at("account", "amount") }
    assert_equal [ [ "Hosting", "1900.05" ], [ "Processing fees", "300.00" ] ], response["expenses"].map { it.values_at("account", "amount") }
    assert_equal [ "10000.00", "2200.05", "7799.95" ], response.values_at("total_revenue", "total_expenses", "net_income")
  end

  test "balance sheet balances and separates earlier earnings" do
    response = holocron("balance-sheet", "--book", "Studio", "--as-of", "2025-01-31")

    assert_equal [ "58993.00", "1200.05", "57792.95" ], response.values_at("total_assets", "total_liabilities", "total_equity")
    assert_equal "58993.00", response["total_liabilities_and_equity"]
    assert_equal [ "7799.95", "-7.00" ], response.values_at("retained_earnings", "current_year_earnings")
  end

  test "entries show every posting as a debit or credit" do
    entry = holocron("entries", "--book", "Studio", "--from", "2024-01-01", "--to", "2024-01-31")["entries"].sole

    assert_equal "2024-01-10", entry["date"]
    assert_equal [
      { "account" => "Checking", "debit" => "9700.00" },
      { "account" => "Processing fees", "debit" => "300.00" },
      { "account" => "Subscriptions", "credit" => "10000.00" }
    ], entry["postings"]
    assert_equal [ entry ], holocron("entries", "--book", "Studio", "--id", entry["id"].to_s)["entries"]
  end

  test "an account's totals cover every match, not only the page shown" do
    query = [ "entries", "--book", "Studio", "--account", "Hosting", "--to", "2024-12-31", "--limit", "2" ]
    first, last = holocron(*query), holocron(*query, "--offset", "2")

    [ first, last ].each do |page|
      assert_equal [ "2000.05", "100.00", "1900.05" ], page["account"].values_at("total_debits", "total_credits", "net_activity")
      assert_equal [ nil, "2024-12-31", 3 ], page.values_at("from", "to", "matching_entries")
    end
    assert_equal [ 2, nil ], [ first, last ].pluck("next_offset")
    assert_equal %w[ 2024-02-10 2024-03-10 2024-04-10 ], (first["entries"] + last["entries"]).pluck("date")
  end

  test "search ignores case and treats wildcards literally" do
    books(:studio).journal_entries.create!(date: "2024-05-01", description: "CAFÉ refund: 50% off", notes: "Ticket_9", postings_attributes: [
      { account: accounts(:checking), amount_cents: -1, description: "Wire 42" }, { account: accounts(:subscriptions), amount_cents: 1 }
    ])

    assert_equal [ 1, 1, 1, 1, 0 ], [ "50% OFF", "CAFÉ", "ticket_9", "wire 42", "Ticket%9" ].map { holocron("entries", "--book", "Studio", "--search", it)["matching_entries"] }
  end

  test "books and accounts can be chosen by id, and never cross books" do
    checking = accounts(:checking)
    response = holocron("entries", "--book", checking.book_id.to_s, "--account", checking.id.to_s)

    assert_equal [ "Studio", "Checking" ], [ response["book"]["name"], response["account"]["name"] ]
    assert_equal [ "Checking", "Rent" ], error("entries", "--book", "Rental", "--account", checking.id.to_s)["accounts"]
  end

  test "mistakes explain how to recover" do
    assert_equal [ "Rental", "Studio" ], error("accounts", "--book", "Studo")["books"]
    assert_includes error("balance")["commands"], "balance-sheet"
    assert_equal "income-statement needs --from and --to", error("income-statement", "--book", "Studio")["error"]
    assert_match "doesn't accept --from", error("balance-sheet", "--book", "Studio", "--from", "2024-01-01")["error"]
    assert_match "YYYY-MM-DD", error("accounts", "--book", "Studio", "--as-of", "12/31/2024")["error"]
    assert_match "--from is after --to", error("entries", "--book", "Studio", "--from", "2024-02-01", "--to", "2024-01-01")["error"]
    assert_match "Unexpected argument", error("accounts", "Studio")["error"]
    assert_match "--limit", error("entries", "--book", "Studio", "--limit", "9" * 30)["error"]
  end

  test "an option's value is never read as a request for help" do
    assert_equal 0, holocron("entries", "--book", "Studio", "--search", "-h")["matching_entries"]
    assert_match "No book matches", error("accounts", "--book", "--help")["error"]
  end

  test "an entry's id is a decimal number, and only finds entries in the chosen book" do
    id = books(:studio).journal_entries.first.id.to_s

    assert_equal id.to_i, holocron("entries", "--book", "Studio", "--id", "0#{id}")["entries"].sole["id"]
    assert_equal 0, holocron("entries", "--book", "Rental", "--id", id)["matching_entries"]
    assert_match "Invalid argument", error("entries", "--book", "Studio", "--id", "0x1")["error"]
  end

  test "balances default to the computer's date, not the date in UTC" do
    original, ENV["TZ"] = ENV["TZ"], "Pacific/Kiritimati"
    travel_to Time.new(2025, 1, 1, 2) do
      assert_equal "2025-01-01", holocron("balance-sheet", "--book", "Studio")["as_of"]
    end
  ensure
    ENV["TZ"] = original
  end

  test "drafts are never reported" do
    draft_id = JournalEntry.insert!({ book_id: books(:rental).id, date: "2024-01-01", description: "Draft" }, returning: :id).first["id"]
    Posting.insert_all!([ { book_id: books(:rental).id, journal_entry_id: draft_id, account_id: accounts(:rent).id, amount_cents: 100 } ])

    assert_equal 0, holocron("entries", "--book", "Rental")["matching_entries"]
    assert_equal 0, holocron("entries", "--book", "Rental", "--id", draft_id.to_s)["matching_entries"]
    assert_equal "0.00", holocron("entries", "--book", "Rental", "--account", "Rent")["account"]["net_activity"]
  end

  test "one command line can answer for one book after another" do
    output = StringIO.new
    command_line = CommandLine.new(output:)
    [ "Studio", "Rental" ].each { command_line.run([ "accounts", "--book", it ]) }

    assert_equal [ "Studio", "Rental" ], output.string.lines.map { JSON.parse(it)["book"]["name"] }
  end

  test "commands run with writes blocked" do
    book, errors = books(:studio), StringIO.new
    command_line = CommandLine.new(output: StringIO.new, errors:)
    command_line.define_singleton_method(:books) { book.update!(name: "Changed") }

    assert_equal 1, command_line.run([ "books" ])
    assert_match "readonly mode", errors.string
    assert_equal "Studio", book.reload.name
  end

  test "the executable works from another directory" do
    help, _, status = run_executable("--help", chdir: Dir.tmpdir)

    assert status.success?
    CommandLine::USAGE.each_key { assert_match "holocron #{it}", help }
  end

  test "text that isn't valid UTF-8 is still answered in JSON" do
    assert_match "Unknown command", error("\xFF")["error"]
    assert_match /invalid byte sequence/i, error("accounts", "--book", "\xFF")["error"]
  end

  test "queries are never logged, because they can hold private details" do
    environment = { "RAILS_ENV" => "production", "RAILS_LOG_LEVEL" => "debug", "SECRET_KEY_BASE" => "x" * 64 }
    output, errors, status = run_executable("books", database: Book.connection_db_config.database, environment:)

    assert status.success?, errors
    assert_equal [ "Rental", "Studio" ], JSON.parse(output)["books"].pluck("name")
  end

  test "a missing or unreadable database is reported, not created or changed" do
    Dir.mktmpdir do |directory|
      _, errors, status = run_executable("books", database: "#{directory}/missing.sqlite3")
      assert_equal 1, status.exitstatus
      assert_match "bin/setup", JSON.parse(errors)["help"]
      assert_empty Dir.children(directory)

      File.write("#{directory}/notes.txt", "Not a database")
      _, errors, status = run_executable("books", database: "#{directory}/notes.txt")
      assert_equal 1, status.exitstatus
      assert_match "notes.txt", JSON.parse(errors)["database"]
      assert_equal "Not a database", File.read("#{directory}/notes.txt")
    end
  end

  private
    def run_executable(*arguments, database: nil, environment: {}, **options)
      environment = { **environment, "DATABASE_URL" => "sqlite3:#{database}" } if database
      Open3.capture3(environment, Rails.root.join("bin/holocron").to_s, *arguments, **options)
    end

    def holocron(*arguments)
      output, errors = StringIO.new, StringIO.new
      assert_equal 0, CommandLine.new(output:, errors:).run(arguments), errors.string
      JSON.parse(output.string)
    end

    def error(*arguments)
      output, errors = StringIO.new, StringIO.new
      assert_equal 1, CommandLine.new(output:, errors:).run(arguments)
      assert_empty output.string
      JSON.parse(errors.string)
    end
end
