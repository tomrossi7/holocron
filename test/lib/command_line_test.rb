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
      { "id" => books(:rental).id, "name" => "Rental", "entries" => 0, "first_entry" => nil, "last_entry" => nil, "sources" => [] },
      { "id" => books(:studio).id, "name" => "Studio", "entries" => 6, "first_entry" => "2023-12-31", "last_entry" => "2025-01-10", "sources" => [] }
    ], holocron("books")["books"]
  end

  test "accounts gives balances as of a date, except for revenue and expenses" do
    response = holocron("accounts", "--book-id", studio, "--as-of", "2024-03-31")
    accounts = response["accounts"].index_by { it["name"] }

    assert_equal [ "USD", "2024-03-31" ], response.values_at("currency", "as_of")
    assert_equal "2025-01-10", response["book"]["last_entry"]
    assert_equal [ "58900.00", "1200.05", "0.00" ], accounts.values_at("Checking", "Credit card", "Savings").pluck("balance")
    assert_not accounts["Hosting"].key?("balance")
    assert_not accounts["Subscriptions"].key?("balance")
  end

  test "income statement lists the largest amounts first" do
    response = holocron("income-statement", "--book-id", studio, "--from", "2024-01-01", "--to", "2024-12-31")

    assert_equal [ [ "Subscriptions", "10000.00" ] ], response["revenue"].map { it.values_at("account", "amount") }
    assert_equal [ [ "Hosting", "1900.05" ], [ "Processing fees", "300.00" ] ], response["expenses"].map { it.values_at("account", "amount") }
    assert_equal [ "10000.00", "2200.05", "7799.95" ], response.values_at("total_revenue", "total_expenses", "net_income")
  end

  test "balance sheet balances and separates earlier earnings" do
    response = holocron("balance-sheet", "--book-id", studio, "--as-of", "2025-01-31")

    assert_equal [ "58993.00", "1200.05", "57792.95" ], response.values_at("total_assets", "total_liabilities", "total_equity")
    assert_equal "58993.00", response["total_liabilities_and_equity"]
    assert_equal [ "7799.95", "-7.00" ], response.values_at("retained_earnings", "current_year_earnings")
  end

  test "entries show every posting as a debit or credit" do
    entry = holocron("entries", "--book-id", studio, "--from", "2024-01-01", "--to", "2024-01-31")["entries"].sole

    assert_equal "2024-01-10", entry["date"]
    assert_equal [
      { "account_id" => accounts(:checking).id, "account" => "Checking", "debit" => "9700.00" },
      { "account_id" => accounts(:processing_fees).id, "account" => "Processing fees", "debit" => "300.00" },
      { "account_id" => accounts(:subscriptions).id, "account" => "Subscriptions", "credit" => "10000.00" }
    ], entry["postings"].map { it.except("id") }
    assert_equal [ entry ], holocron("entries", "--book-id", studio, "--id", entry["id"].to_s)["entries"]
  end

  test "an account's totals cover every match, not only the page shown" do
    query = [ "entries", "--book-id", studio, "--account-id", id(:hosting), "--to", "2024-12-31", "--limit", "2" ]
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

    assert_equal [ 1, 1, 1, 1, 0 ], [ "50% OFF", "CAFÉ", "ticket_9", "wire 42", "Ticket%9" ].map { holocron("entries", "--book-id", studio, "--search", it)["matching_entries"] }
  end

  test "books and accounts are found by id alone, and never across books" do
    books(:rental).update!(name: studio)
    accounts(:savings).update!(name: id(:checking))
    response = holocron("entries", "--book-id", studio, "--account-id", id(:checking))

    assert_equal [ "Studio", "Checking" ], [ response["book"]["name"], response["account"]["name"] ]
    assert_match "No account in this book", error("entries", "--book-id", rental, "--account-id", id(:checking))["error"]
    assert_match "No book has the id 0", error("accounts", "--book-id", "0")["error"]
    [ %w[ --book-id Studio ], [ "--book-id", studio, "--account-id", "Checking" ] ].each { assert_match "Invalid argument", error("entries", *it)["error"] }
  end

  test "mistakes explain how to recover" do
    assert_includes error("balance")["commands"], "balance-sheet"
    assert_equal "income-statement needs --from and --to", error("income-statement", "--book-id", studio)["error"]
    assert_match "doesn't accept --from", error("balance-sheet", "--book-id", studio, "--from", "2024-01-01")["error"]
    assert_match "YYYY-MM-DD", error("accounts", "--book-id", studio, "--as-of", "12/31/2024")["error"]
    assert_match "--from is after --to", error("entries", "--book-id", studio, "--from", "2024-02-01", "--to", "2024-01-01")["error"]
    assert_match "Unexpected argument", error("accounts", "Studio")["error"]
    assert_match "--limit", error("entries", "--book-id", studio, "--limit", "9" * 30)["error"]
  end

  test "an option's value is never read as a request for help" do
    assert_equal 0, holocron("entries", "--book-id", studio, "--search", "-h")["matching_entries"]
    assert_match "Invalid argument", error("accounts", "--book-id", "--help")["error"]
  end

  test "an entry's id is a decimal number, and only finds entries in the chosen book" do
    id = books(:studio).journal_entries.first.id.to_s

    assert_equal id.to_i, holocron("entries", "--book-id", studio, "--id", "0#{id}")["entries"].sole["id"]
    assert_equal 0, holocron("entries", "--book-id", rental, "--id", id)["matching_entries"]
    assert_match "Invalid argument", error("entries", "--book-id", studio, "--id", "0x1")["error"]
  end

  test "balances default to the computer's date, not the date in UTC" do
    original, ENV["TZ"] = ENV["TZ"], "Pacific/Kiritimati"
    travel_to Time.new(2025, 1, 1, 2) do
      assert_equal "2025-01-01", holocron("balance-sheet", "--book-id", studio)["as_of"]
    end
  ensure
    ENV["TZ"] = original
  end

  test "a voided entry is shown only by its id, and never counted" do
    entry = post("2026-01-01", checking: 9_00, hosting: -9_00)
    edit("id" => entry.id, "version" => 0, "edited_by" => "owner@example.com", "voided" => true)

    account = [ "entries", "--book-id", studio, "--account-id", id(:checking), "--from", "2026-01-01" ]
    [ account, [ *account, "--unmatched" ], [ *account, "--id", entry.id.to_s ] ].each { assert_equal "0.00", holocron(*it)["account"]["net_activity"] }
    assert_equal [ 0, 0 ], [ account, [ *account, "--unmatched" ] ].map { holocron(*it)["matching_entries"] }
    assert holocron("entries", "--book-id", studio, "--id", entry.id.to_s)["entries"].sole["voided"]
    assert_equal [ 6, "2025-01-10" ], holocron("books")["books"].last.values_at("entries", "last_entry")
    assert_equal "2025-01-10", holocron("accounts", "--book-id", studio)["book"]["last_entry"]
  end

  test "a voided entry's source is still listed, because its ids are still used" do
    posted = holocron("post", "--book-id", studio, input: submission)["posted"]
    edit(**posted.slice("id", "version"), "edited_by" => "owner@example.com", "voided" => true)

    assert_equal [ "First Harbor" ], holocron("books")["books"].last["sources"]
  end

  test "one command line can answer for one book after another" do
    output = StringIO.new
    command_line = CommandLine.new(output:)
    [ studio, rental ].each { command_line.run([ "accounts", "--book-id", it ]) }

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
    [ [ "\xFF" ], [ "accounts", "--book-id", "\xFF" ], [ "accounts", "--book-id", studio, "--", "\xFF" ] ].each do |arguments|
      assert_match "UTF-8", error(*arguments)["error"]
    end
  end

  test "text in other languages works whatever the computer's locale" do
    with_copied_database do |database|
      output, errors, status = run_executable("entries", "--book-id", studio, "--search", "Café", database:, environment: { "LC_ALL" => "C" })

      assert status.success?, errors
      assert_equal 0, JSON.parse(output)["matching_entries"]
    end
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

  test "a posted entry reads back with everything that was recorded" do
    posted = holocron("post", "--book-id", studio, input: submission)["posted"]

    assert_equal submission.except("recorded_by"), posted.except("id", "version").merge("postings" => posted["postings"].map { it.except("id", "account") })
    assert_equal users(:owner), JournalEntry.find(posted["id"]).recorded_by
    assert_equal posted, holocron("entries", "--book-id", studio, "--id", posted["id"].to_s)["entries"].sole
    assert_equal [ "First Harbor" ], holocron("books")["books"].last["sources"]
  end

  test "a source record can be any JSON" do
    posted = holocron("post", "--book-id", studio, input: { **submission, "source_record" => { "amount" => -12.5 } })["posted"]

    assert_equal '{"amount":-12.5}', posted["source_record"]
  end

  test "a repeated post shows the entry that already exists" do
    posted = holocron("post", "--book-id", studio, input: submission)["posted"]
    without_id = submission.except("external_id")

    repeated = error("post", "--book-id", studio, input: submission)
    assert_equal posted, repeated["recorded_as"]
    assert_match "external_id is already recorded for this source", repeated["error"]
    assert_equal [ posted ], error("post", "--book-id", studio, input: without_id)["similar_entries"]
    assert_not_equal posted["id"], holocron("post", "--book-id", studio, input: { **without_id, "distinct_from" => [ posted["id"] ] })["posted"]["id"]
  end

  test "mistakes in a submission are explained, and nothing is posted" do
    hosting, checking = submission["postings"]
    {
      { "postings" => [ hosting, { **checking, "credit" => "12.00" } ] } => "Postings must balance",
      { "postings" => [ hosting, { **checking, "credit" => 12.5 } ] } => "text with two decimals",
      { "postings" => [ hosting, { **checking, "debit" => "12.50" } ] } => "either a debit or a credit",
      { "postings" => [ hosting, { **checking, "account_id" => 0 } ] } => "No account in this book has the id 0",
      { "postings" => [ hosting, { **checking, "account_id" => accounts(:rent).id } ] } => "No account in this book",
      { "postings" => [ hosting, { **checking, "account_id" => id(:checking) } ] } => "account_id must be a whole number",
      { "postings" => [ hosting, checking.except("account_id") ] } => "account_id must be a whole number",
      { "postings" => [ hosting, { **checking, "account" => "Checking" } ] } => "Unknown field in a posting: account",
      { "postings" => [ hosting, { **checking, "description" => { "a" => 1 } } ] } => "description must be text",
      { "postings" => [ { **hosting, "debit" => "0.00" }, { **checking, "credit" => "0.00" } ] } => "Amounts are positive",
      { "source_record" => "ACH\0HOST" } => "without null characters",
      { "distinct_from" => 1 } => "must be a list of entry ids",
      { "date" => "3/4/2025" } => "YYYY-MM-DD",
      { "memo" => "Oops" } => "Unknown field in the entry: memo",
      { "book_id" => books(:rental).id } => "Unknown field in the entry: book_id",
      { "recorded_by" => "stranger@example.com" } => "recorded_by must be the email address"
    }.each do |change, message|
      assert_no_difference(-> { JournalEntry.count }) { assert_match message, error("post", "--book-id", studio, input: { **submission, **change })["error"] }
    end
    assert_match "Can't read the entry", error("post", "--book-id", studio, input: "{")["error"]
    assert_match "UTF-8", error("post", "--book-id", studio, input: "{\"notes\":\"\xE9\"}")["error"]
  end

  test "an edit reads back, and an outdated one shows the current entry" do
    posted = holocron("post", "--book-id", studio, input: submission)["posted"]
    hosting, checking = posted["postings"]
    change = { **posted.slice("id", "version"), "edited_by" => "bookkeeper@example.com", "notes" => "Interest is 2.50 of it",
      "postings" => [ { **hosting.except("account"), "debit" => "10.00" }, checking.slice("id", "account_id", "credit"), { "id" => nil, "account_id" => accounts(:interest).id, "debit" => "2.50" } ] }
    edited = edit(change)

    assert_equal [ 1, *submission.values_at("date", "source_record") ], edited.values_at("version", "date", "source_record")
    assert_equal users(:bookkeeper), JournalEntry.find(posted["id"]).edited_by
    assert_equal [ { **hosting, "debit" => "10.00" }, checking ], edited["postings"].first(2)
    assert_equal edited, holocron("entries", "--book-id", studio, "--id", posted["id"].to_s)["entries"].sole

    refused = error("edit", "--book-id", studio, input: change)
    assert_match "at version 1, not 0", refused["error"]
    assert_equal edited, refused["entry"]
    assert_equal edited, error("post", "--book-id", studio, input: submission)["recorded_as"]
    assert_match "No journal entry in this book", error("edit", "--book-id", rental, input: change.except("postings"))["error"]
  end

  test "mistakes in an edit are explained, and nothing changes" do
    entry = post("2025-03-04", hosting: 4_50, checking: -4_50)
    shown = holocron("entries", "--book-id", studio, "--id", entry.id.to_s)["entries"].sole["postings"]
    hosting, checking = shown.map { it.except("account") }
    other = JournalEntry.first.posting_ids.first
    {
      { "postings" => shown } => "Unknown field in a posting: account",
      { "postings" => [ hosting, { **checking, "credit" => "4.00" } ] } => "Postings must balance",
      { "postings" => [ hosting, { **checking, "id" => hosting["id"] } ] } => "only once",
      { "postings" => [ hosting, { **checking, "id" => other } ] } => "one of this entry's",
      { "postings" => [ hosting, { **checking, "id" => "7" } ] } => "whole number",
      { "description" => " " } => "Description can't be blank",
      { "date" => nil } => "YYYY-MM-DD",
      { "voided" => "yes" } => "true or false",
      { "voided" => true, "edited_by" => nil } => "edited_by must be the email address",
      { "voided" => true, "version" => nil } => "whole numbers",
      { "source" => "Bayside" } => "Unknown field in the edit: source",
      { "description" => "Changed", "user" => "owner@example.com" } => "Unknown field in the edit: user",
      {} => "Say what to change"
    }.each do |change, message|
      assert_no_changes(-> { [ entry.reload.attributes, entry.postings.map(&:attributes) ] }) do
        assert_match message, error("edit", "--book-id", studio, input: { "id" => entry.id, "version" => 0, "edited_by" => "owner@example.com", **change })["error"]
      end
    end
  end

  test "agents editing the same version at once don't undo each other" do
    with_copied_database do |database|
      posted = JSON.parse(run_executable("post", "--book-id", studio, database:, stdin_data: submission.to_json).first)["posted"]
      results = 4.times.map { |number|
        Thread.new { run_executable("edit", "--book-id", studio, database:, stdin_data: { **posted.slice("id", "version"), "edited_by" => "owner@example.com", "notes" => "Note #{number}" }.to_json) }
      }.map(&:value)

      won, refused = results.partition { |_, _, status| status.success? }
      assert_equal [ JSON.parse(won.sole.first)["edited"] ], refused.map { |_, errors, _| JSON.parse(errors)["entry"] }.uniq
    end
  end

  test "writing can be turned off" do
    with_copied_database do |database|
      pair = [ "--book-id", studio, "--feed-entry-id", "1", "--posting-id", "1" ]
      { [ "post", "--book-id", studio ] => submission, [ "edit", "--book-id", studio ] => { "id" => 1 }, [ "import", "--book-id", studio, "--account-id", id(:checking) ] => BATCH, [ "match", *pair ] => nil, [ "unmatch", *pair ] => nil,
        [ "reconcile", "--book-id", studio, "--account-id", id(:checking) ] => STATEMENT, [ "remove-reconciliation", "--book-id", studio, "--reconciliation-id", "1", "--version", "0" ] => nil }.each do |arguments, input|
        _, errors, status = run_executable(*arguments, database:, stdin_data: input.to_json, environment: { "HOLOCRON_READ_ONLY" => "1" })

        assert_equal 1, status.exitstatus
        assert_match "HOLOCRON_READ_ONLY", JSON.parse(errors)["error"]
      end
    end
  end

  test "commands that read open the database read-only" do
    with_copied_database do |database|
      assert run_executable("reconciliations", "--book-id", studio, database:).last.success?
      system "sqlite3", database, "PRAGMA journal_mode = DELETE", out: File::NULL, exception: true

      assert_no_changes(-> { File.binread(database) }) { run_executable("books", database:) }
      assert_not run_executable("reconciliations", "--book-id", studio, database:).last.success?
    end
  end

  test "agents posting the same transaction at once record it once, with or without an id" do
    [ submission, submission.except("external_id") ].each do |submission|
      with_copied_database do |database|
        results = 4.times.map { Thread.new { run_executable("post", "--book-id", studio, database:, stdin_data: submission.to_json) } }.map(&:value)

        assert_equal 1, results.count { |_, _, status| status.success? }
        assert results.all? { |output, errors, _| "#{output}#{errors}".match?(/"posted"|"recorded_as"|"similar_entries"/) }
        assert_equal 1, JSON.parse(run_executable("books", database:).first)["books"].last["entries"]
      end
    end
  end

  test "an import reads back from a fresh process, with metadata only on request" do
    with_copied_database do |database|
      imported = JSON.parse(run_executable("import", "--book-id", studio, "--account-id", id(:credit_card), database:, stdin_data: BATCH.to_json).first)
      assert_equal [ 2, 0, "20.00", "4.50" ], imported.values_at("added", "already_stored", "money_in", "money_out")

      query = [ "feed-entries", "--book-id", studio, "--account-id", id(:credit_card) ]
      plain, detailed = [ query, [ *query, "--metadata" ] ].map { JSON.parse(run_executable(*it, database:).first) }
      assert_equal [ "20.00", "4.50" ], plain["account"].values_at("money_in", "money_out")
      assert_equal BATCH["feed_entries"].map { it.except("metadata").merge("account_id" => accounts(:credit_card).id) }, plain["feed_entries"].map { it.except("id", "account", "source", "import_id") }
      assert_equal [ BATCH["feed_entries"].first["metadata"], nil ], detailed["feed_entries"].pluck("metadata")
      assert_equal [ imported["import_id"] ], plain["feed_entries"].pluck("import_id").uniq
    end
  end

  test "feed entries store the same sign as the posting for the same transaction" do
    import BATCH, account: :credit_card
    post "2025-03-04", hosting: 4_50, credit_card: -4_50

    assert_equal accounts(:credit_card).postings.last.amount_cents, accounts(:credit_card).feed_entries.find_by!(external_id: "TX-1").amount_cents
  end

  test "feed entries can be filtered, paged and never cross books" do
    import BATCH

    assert_equal [ "Payment" ], holocron("feed-entries", "--book-id", studio, "--search", "PAY")["feed_entries"].pluck("description")
    assert_equal [ "Café" ], holocron("feed-entries", "--book-id", studio, "--to", "2025-03-04")["feed_entries"].pluck("description")
    page = holocron("feed-entries", "--book-id", studio, "--account-id", id(:checking), "--limit", "1")
    assert_equal [ 1, 2, 1, "20.00" ], [ page["feed_entries"].size, *page.values_at("matching_entries", "next_offset"), page["account"]["money_in"] ]
    assert_equal 0, holocron("feed-entries", "--book-id", rental)["matching_entries"]
    assert_equal 0, holocron("feed-entries", "--book-id", rental, "--id", page["feed_entries"].sole["id"].to_s)["matching_entries"]
    assert_equal [ [], [ "First Harbor card" ] ], holocron("books")["books"].pluck("sources")
  end

  test "an import that can't be saved lists every problem and how to resolve it" do
    import BATCH
    coffee, payment = BATCH["feed_entries"]
    refused = error("import", "--book-id", studio, "--account-id", id(:checking), input: { **BATCH, "feed_entries" => [ { **coffee, "money_out" => "5.00" }, { **payment, "description" => "Pmt" } ] })

    assert_equal [ [ 0, "changed" ], [ 1, "similar" ] ], refused["problems"].map { it.values_at("index", "problem") }
    assert_equal %w[ changed similar ], refused["help"].keys
    assert_equal [ "5.00", "4.50" ], refused["problems"].first.then { [ it["submitted"]["money_out"], it["existing"].sole["money_out"] ] }

    answer = { **payment, "description" => "Pmt", "distinct_from" => refused["problems"].last["existing"].pluck("id") }
    assert_equal [ 1, 1 ], import({ **BATCH, "feed_entries" => [ coffee, answer ] }).values_at("added", "already_stored")
  end

  test "mistakes in a batch are all reported, and nothing is imported" do
    good = BATCH["feed_entries"].last
    mistakes = {
      { **good, "money_in" => 20 } => "text with two decimals",
      { **good, "money_in" => "-20.00" } => "Amounts are positive",
      { **good, "money_out" => "20.00" } => "either money_in or money_out",
      { **good, "date" => "2025-02-30" } => "YYYY-MM-DD",
      good.except("date") => "Date must be a real date",
      { **good, "amount" => "20.00" } => "Unknown field in a feed entry: amount",
      { **good, "external_id" => 7 } => "External_id must be text",
      { **good, "distinct_from" => "1" } => "list of entry ids",
      "Payment" => "a JSON object"
    }
    assert_no_difference(-> { FeedEntry.count }) do
      problems = error("import", "--book-id", studio, "--account-id", id(:checking), input: { **BATCH, "feed_entries" => [ good, *mistakes.keys ] })["problems"]
      assert_equal (1..mistakes.size).to_a, problems.pluck("index")
      problems.zip(mistakes.values) { |problem, message| assert_match message, problem["message"] }

      invalid = [ { **good, "description" => " " }, { **good, "metadata" => [ 1 ] } ]
      problems = error("import", "--book-id", studio, "--account-id", id(:checking), input: { **BATCH, "feed_entries" => invalid })["problems"]
      assert_equal [ "Description can't be blank", "Metadata must be a JSON object" ], problems.pluck("message")
    end
  end

  test "a batch needs a source, rows and an account that sources report on" do
    assert_match "source can't be blank", error("import", "--book-id", studio, "--account-id", id(:checking), input: BATCH.except("source"))["error"]
    assert_match "at least one", error("import", "--book-id", studio, "--account-id", id(:checking), input: { **BATCH, "feed_entries" => [] })["error"]
    assert_match "Can't read the batch", error("import", "--book-id", studio, "--account-id", id(:checking), input: "[")["error"]
    assert_equal [ { "id" => accounts(:rental_checking).id, "name" => "Checking" } ], error("import", "--book-id", rental, "--account-id", id(:rent), input: BATCH)["accounts"]
  end

  test "an import waits for another to finish, then sees what it stored" do
    with_copied_database do |database|
      payment = { book_id: books(:studio).id, account_id: accounts(:checking).id, import_id: "1", date: "2025-03-05", description: "Payment",
        amount_cents: 20_00, source: BATCH["source"], created_at: "2025-03-06" }
      other, waiting = SQLite3::Database.new(database), nil
      other.transaction(:immediate) do
        waiting = Thread.new { run_executable("import", "--book-id", studio, "--account-id", id(:checking), database:, stdin_data: BATCH.to_json) }
        sleep 2 # Long enough for the import to start and reach the lock.
        other.execute "INSERT INTO feed_entries (#{payment.keys.join(", ")}) VALUES (#{([ "?" ] * payment.size).join(", ")})", payment.values
      end

      output, errors, = waiting.value
      assert_empty errors
      assert_equal [ 1, 1 ], JSON.parse(output).values_at("added", "already_stored")
    end
  end

  test "a match shows on both sides, and leaves both unmatched lists" do
    posting = holocron("post", "--book-id", studio, input: submission)["posted"]["postings"].last
    import({ "source" => "First Harbor", "feed_entries" => [ { "date" => "2025-03-07", "description" => "ACH HOST CO", "money_out" => "12.50" } ] })
    unmatched = -> {
      entries, feed = [ "entries", "feed-entries" ].map { holocron(it, "--book-id", studio, "--account-id", id(:checking), "--unmatched", "--from", "2025-01-01") }
      [ entries["entries"].size, entries["account"]["total_credits"], feed["matching_entries"] ]
    }
    feed_entry = holocron("feed-entries", "--book-id", studio, "--unmatched")["feed_entries"].sole
    pair = [ "--book-id", studio, "--feed-entry-id", feed_entry["id"].to_s, "--posting-id", posting["id"].to_s ]
    assert_equal [ 2, "19.50", 1 ], unmatched.call

    matched = holocron("match", *pair)["matched"]
    assert_equal [ 1, "7.00", 0 ], unmatched.call
    assert_equal [ posting["id"], matched["entry"]["id"] ], matched["feed_entry"].values_at("posting_id", "entry_id")
    assert_equal [ nil, feed_entry["id"] ], matched["entry"]["postings"].pluck("feed_entry_id")
    assert_equal matched["feed_entry"], holocron("feed-entries", "--book-id", studio, "--id", feed_entry["id"].to_s)["feed_entries"].sole
    assert_equal matched["entry"], holocron("entries", "--book-id", studio, "--id", matched["entry"]["id"].to_s)["entries"].sole

    assert_match "another posting", error("unmatch", *pair[..-2], accounts(:checking).postings.first.id.to_s)["error"]
    assert_equal feed_entry, holocron("unmatch", *pair)["unmatched"]["feed_entry"]
    assert_equal [ 2, "19.50", 1 ], unmatched.call
  end

  test "a refused match says why and shows both sides" do
    import BATCH
    coffee, payment = accounts(:checking).feed_entries.order(:date).to_a
    wrong = accounts(:checking).postings.last
    refused = error("match", "--book-id", studio, "--feed-entry-id", coffee.id.to_s, "--posting-id", wrong.id.to_s)

    assert_match "exactly the same amount", refused["error"]
    assert_equal [ coffee.id, wrong.journal_entry_id ], [ refused["feed_entry"]["id"], refused["entry"]["id"] ]
    assert_match "No posting", error("match", "--book-id", studio, "--feed-entry-id", payment.id.to_s, "--posting-id", "0")["error"]
    assert_match "No feed entry", error("match", "--book-id", rental, "--feed-entry-id", payment.id.to_s, "--posting-id", wrong.id.to_s)["error"]
    assert_match "needs --account-id", error("entries", "--book-id", studio, "--unmatched")["error"]
    assert_match "asset or a liability", error("entries", "--book-id", studio, "--unmatched", "--account-id", id(:hosting))["error"]
  end

  test "a source's change to a matched transaction shows what it's matched to" do
    import BATCH
    coffee = accounts(:checking).feed_entries.find_by!(external_id: "TX-1")
    posting = post("2025-03-04", hosting: 4_50, checking: -4_50).postings.last
    assert coffee.match(posting)

    refused = error("import", "--book-id", studio, "--account-id", id(:checking), input: { **BATCH, "feed_entries" => [ { **BATCH["feed_entries"].first, "money_out" => "5.50" } ] })
    assert_equal [ "changed", posting.id ], refused["problems"].sole.then { [ it["problem"], it["existing"].sole["posting_id"] ] }
    assert_match "posting_id", refused["help"]["changed"]
  end

  test "a match that waits while its import is undone says the feed entry is gone" do
    with_copied_database do |database|
      run_executable("import", "--book-id", studio, "--account-id", id(:checking), database:, stdin_data: BATCH.to_json)
      posted = JSON.parse(run_executable("post", "--book-id", studio, database:, stdin_data: submission.to_json).first)["posted"]
      id = JSON.parse(run_executable("feed-entries", "--book-id", studio, database:).first)["feed_entries"].first["id"]
      other, waiting = SQLite3::Database.new(database), nil
      other.transaction(:immediate) do
        waiting = Thread.new { run_executable("match", "--book-id", studio, "--feed-entry-id", id.to_s, "--posting-id", posted["postings"].last["id"].to_s, database:) }
        sleep 2 # Long enough for the match to start and reach the lock.
        other.execute "DELETE FROM feed_entries"
      end

      assert_match "No feed entry", JSON.parse(waiting.value[1])["error"]
    end
  end

  test "agents matching at once never share a posting or replace each other's match" do
    with_copied_database do |database|
      coffee = { "date" => "2025-03-04", "description" => "Coffee", "money_out" => "12.50" }
      run_executable("import", "--book-id", studio, "--account-id", id(:checking), database:, stdin_data: { "source" => "Bank", "feed_entries" => [ coffee ] * 2 }.to_json)
      record = ->(submission) { JSON.parse(run_executable("post", "--book-id", studio, database:, stdin_data: submission.to_json).first)["posted"] }
      first = record[submission]
      second = record[{ **submission, "external_id" => "TX-2", "distinct_from" => [ first["id"] ] }]
      postings = [ first, second ].map { it["postings"].last["id"] }

      feed_entries = JSON.parse(run_executable("feed-entries", "--book-id", studio, database:).first)["feed_entries"].pluck("id")
      results = feed_entries.product(postings).map { |feed_entry, posting|
        Thread.new { run_executable("match", "--book-id", studio, "--feed-entry-id", feed_entry.to_s, "--posting-id", posting.to_s, database:) }
      }.map(&:value)

      won = results.filter_map { |output, _, status| JSON.parse(output)["matched"]["feed_entry"].values_at("id", "posting_id") if status.success? }
      stored = JSON.parse(run_executable("feed-entries", "--book-id", studio, database:).first)["feed_entries"].filter_map { it.values_at("id", "posting_id") if it["posting_id"] }
      assert_equal won.sort, stored
      assert results.reject { |_, _, status| status.success? }.all? { |_, errors, _| errors.include?("Nothing was changed") }
    end
  end

  test "a first statement is reconciled by naming what's outstanding, and refused with the difference until it agrees" do
    check = holocron("entries", "--book-id", studio, "--account-id", id(:checking), "--from", "2024-03-10", "--to", "2024-03-10")["entries"].sole["postings"].find { it["account"] == "Checking" }["id"]
    refused = reconcile_error(STATEMENT.merge("outstanding" => []))
    assert_equal [ "800.00", "59800.00", "59000.00" ], refused.values_at("difference", "reported_balance", "book_balance")
    assert_equal 0, holocron("reconciliations", "--book-id", studio)["matching_reconciliations"]

    recorded = reconcile(STATEMENT.merge("outstanding" => [ check ]))["recorded"]
    assert_equal [ accounts(:checking).id, "Checking", "2024-12-31", "59800.00", "59800.00", "0.00", "59000.00", 3, { "postings" => 1, "total" => "-800.00" } ],
      recorded.values_at("account_id", "account", "date", "reported_balance", "accepted_balance", "difference", "book_balance", "postings", "outstanding")
    assert_equal [ recorded ], holocron("reconciliations", "--book-id", studio, "--account-id", id(:checking))["reconciliations"]
  end

  test "a date that's already reconciled is refused without saying whose request did it, even when the totals are the same" do
    postings = [ { "account_id" => accounts(:checking).id, "debit" => "500.00" }, { "account_id" => accounts(:subscriptions).id, "credit" => "500.00" } ]
    first, second = [ "2025-02-03", "2025-02-10" ].map { |date| holocron("post", "--book-id", studio, input: submission.merge("external_id" => date, "date" => date, "postings" => postings))["posted"]["postings"].first["id"] }
    statement = STATEMENT.merge("date" => "2025-02-28", "reported_balance" => "500.00")
    someone_elses = reconcile(statement.merge("postings" => [ { "id" => first, "version" => 0 } ]))["recorded"]

    refused = reconcile_error(statement.merge("postings" => [ { "id" => second, "version" => 0 } ]))
    assert_equal someone_elses, refused["already_recorded"]
    assert_no_match(/succeeded/, refused.to_json)
    assert_match "may not be yours, even if the totals match", refused["help"]
    assert_match "entries --reconciliation-id #{someone_elses["id"]}", refused["help"]
    accepted = holocron("entries", "--book-id", studio, "--reconciliation-id", someone_elses["id"].to_s)["entries"].sole["postings"]
    assert_equal first, accepted.find { it["reconciliation_id"] }["id"]
  end

  test "entries can be limited to what's in a reconciliation, or in none" do
    january = reconcile(STATEMENT.merge("date" => "2024-01-31", "reported_balance" => "59700.00", "outstanding" => []))["recorded"]["id"].to_s
    checking = [ "entries", "--book-id", studio, "--account-id", id(:checking) ]

    accepted, left = holocron("entries", "--book-id", studio, "--reconciliation-id", january), holocron(*checking, "--unreconciled")
    assert_equal [ [ 2, "59700.00" ], [ 3, "-707.00" ] ], [ accepted, left ].map { [ it["matching_entries"], it["account"]["net_activity"] ] }
    assert_equal({ "id" => january.to_i, "version" => 0 }, accepted["reconciliation"])
    assert_equal january.to_i, accepted["entries"].first["postings"].find { it["account"] == "Checking" }["reconciliation_id"]
    assert_equal 2, holocron("entries", "--book-id", studio, "--reconciliation-id", january, "--unmatched")["matching_entries"]
    [ [ "entries", "--reconciliation-id", january ], [ "reconciliations", "--id", january ] ].each { |command, *options| assert_match "#{id(:checking)}, Checking", error(command, "--book-id", studio, "--account-id", id(:savings), *options)["error"] }
    assert_match "needs --account-id", error("entries", "--book-id", studio, "--unreconciled")["error"]
    assert_match "not both", error(*checking, "--unreconciled", "--reconciliation-id", january)["error"]
    assert_includes error("entries", "--book-id", studio, "--account-id", id(:hosting), "--unreconciled")["accounts"].pluck("name"), "Checking"
  end

  test "an accepted posting is corrected by detaching it" do
    january = reconcile(STATEMENT.merge("date" => "2024-01-31", "reported_balance" => "59700.00", "outstanding" => []))["recorded"]["id"]
    entry = holocron("entries", "--book-id", studio, "--from", "2024-01-10", "--to", "2024-01-10")["entries"].sole
    posting = entry["postings"].first["id"]
    assert_match "reconciliation #{january}", error("edit", "--book-id", studio, input: { "id" => entry["id"], "version" => 0, "edited_by" => "owner@example.com", "voided" => true })["error"]

    assert_equal "9700.00", reconcile({ "version" => 0, "detach" => [ posting ] }, "--reconciliation-id", january)["changed"]["difference"]

    edited = edit("id" => entry["id"], "version" => 0, "edited_by" => "owner@example.com", "description" => "Client payment")
    assert_match "version 1, not 0", reconcile_error({ "version" => 1, "attach" => [ { "id" => posting, "version" => 0 } ] }, "--reconciliation-id", january)["error"]
    assert_equal "0.00", reconcile({ "version" => 1, "attach" => [ { "id" => posting, "version" => edited["version"] } ] }, "--reconciliation-id", january)["changed"]["difference"]
    assert_match "already in this reconciliation", reconcile_error({ "version" => 2, "attach" => [ { "id" => posting, "version" => edited["version"] } ] }, "--reconciliation-id", january)["error"]
  end

  test "a reconciliation lists what was outstanding, and which one accepted it later" do
    postings = holocron("entries", "--book-id", studio, "--account-id", id(:checking))["entries"].map { |entry| { "id" => entry["postings"].find { it["account"] == "Checking" }["id"], "version" => entry["version"] } }
    december = reconcile(STATEMENT.merge("postings" => postings.first(2)))["recorded"]["id"]
    january = reconcile(STATEMENT.merge("date" => "2025-01-31", "postings" => postings[2, 1]))["recorded"]["id"]
    assert_match "later reconciliation", reconcile_error(STATEMENT.merge("date" => "2024-03-31", "reported_balance" => "58900.00", "outstanding" => []))["help"]

    response = holocron("reconciliations", "--book-id", studio, "--id", december.to_s, "--limit", "1")
    assert_equal [ 2, 1 ], response.values_at("matching_postings", "next_offset")
    assert_equal({ "id" => january, "date" => "2025-01-31" }, response["outstanding"].sole["accepted_in"])
    assert_not holocron("reconciliations", "--book-id", studio, "--id", december.to_s, "--offset", "1")["outstanding"].sole.key?("accepted_in")
  end

  test "a reconciliation is corrected, changed and removed only at the version that was read" do
    card = reconcile(STATEMENT.merge("reported_balance" => "25.00", "postings" => []), "--account-id", id(:credit_card))["recorded"]
    correction = { "version" => card["version"], "reported_balance" => "-25.00" }
    remove = ->(version) { [ "remove-reconciliation", "--book-id", studio, "--reconciliation-id", card["id"].to_s, "--version", version.to_s ] }

    corrected = reconcile(correction, "--reconciliation-id", card["id"])["changed"]
    assert_equal [ 1, "-25.00" ], corrected.values_at("version", "difference")
    assert corrected.key?("changed_at")
    [ reconcile_error(correction, "--reconciliation-id", card["id"]), reconcile_error({ "version" => 0, "detach" => [] }, "--reconciliation-id", card["id"]), error(*remove.(0)) ].each do |refused|
      assert_match "at version 1, not 0", refused["error"]
      assert_equal corrected, refused["reconciliation"]
      assert_match "entries --reconciliation-id #{card["id"]}", refused["help"]
      assert_no_match(/succeeded/, refused["help"])
    end
    assert_equal card["id"], holocron(*remove.(1))["removed"]["id"]

    checking = reconcile(STATEMENT.merge("reported_balance" => "59000.00", "outstanding" => []))["recorded"]["id"].to_s
    assert_match "Detach them first", error("remove-reconciliation", "--book-id", studio, "--reconciliation-id", checking, "--version", "0")["error"]
  end

  test "mistakes in a reconciliation are explained, and nothing is recorded" do
    {
      STATEMENT => "either postings or outstanding",
      STATEMENT.merge("outstanding" => [], "postings" => []) => "either postings or outstanding",
      STATEMENT.merge("outstanding" => [ 0 ]) => "Posting 0 isn't one of this account's",
      STATEMENT.merge("outstanding" => [ 1, 1 ]) => "only once",
      STATEMENT.merge("postings" => [ 1 ]) => "entry's version",
      STATEMENT.merge("postings" => [], "reported_balance" => 59000.0) => "two decimals",
      STATEMENT.merge("postings" => [], "date" => "12/31/2024") => "YYYY-MM-DD",
      STATEMENT.merge("postings" => []).except("date") => "Date can't be blank",
      STATEMENT.merge("postings" => []).except("reported_balance") => "reported_balance must be given",
      STATEMENT.merge("postings" => [], "recorded_by" => " ") => "Recorded by can't be blank",
      STATEMENT.merge("postings" => [], "notes" => "x") => "Unknown field"
    }.each { |statement, message| assert_match message, reconcile_error(statement)["error"] }
    reconcile_error(STATEMENT.merge("postings" => []), "--account-id", id(:hosting)).then do |refused|
      assert_match "asset or a liability", refused["error"]
      assert_includes refused["accounts"].pluck("name"), "Checking"
    end
    assert_match "not both", reconcile_error(STATEMENT, "--account-id", id(:checking), "--reconciliation-id", 1)["error"]
    assert_equal 0, Reconciliation.count

    id = reconcile(STATEMENT.merge("postings" => []))["recorded"]["id"]
    {
      {} => "version must be", { "version" => "0", "attach" => [] } => "version must be", { "version" => 0 } => "Send either",
      { "version" => 0, "attach" => [], "reported_balance" => "1.00" } => "Send either", { "version" => 0, "recorded_by" => "Grace" } => "Unknown field"
    }.each { |change, message| assert_match message, reconcile_error(change, "--reconciliation-id", id)["error"] }
    assert_match "No reconciliation in this book", error("reconcile", "--book-id", rental, "--reconciliation-id", id.to_s, input: { "version" => 0, "attach" => [] })["error"]
  end

  test "an edit and an acceptance at once can't leave an accepted posting changed" do
    with_copied_database do |database|
      entry = { "date" => "2024-01-02", "description" => "Repair", "recorded_by" => "owner@example.com", "notes" => "Receipt", "postings" => [ { "account_id" => accounts(:hosting).id, "debit" => "45.00" }, { "account_id" => accounts(:checking).id, "credit" => "45.00" } ] }
      posted = JSON.parse(run_executable("post", "--book-id", studio, database:, stdin_data: entry.to_json).first)["posted"]
      hosting, checking = posted["postings"].pluck("id")
      edit = { "id" => posted["id"], "version" => 0, "edited_by" => "owner@example.com", "postings" => [ { "id" => hosting, "account_id" => accounts(:hosting).id, "debit" => "54.00" }, { "id" => checking, "account_id" => accounts(:checking).id, "credit" => "54.00" } ] }
      accept = STATEMENT.merge("reported_balance" => "-45.00", "postings" => [ { "id" => checking, "version" => 0 } ])

      outcomes = [ [ "edit", edit ], [ "reconcile", accept, "--account-id", id(:checking) ] ].map { |command, input, *options|
        Thread.new { run_executable(command, "--book-id", studio, *options, database:, stdin_data: input.to_json).last.success? }
      }.map(&:value)
      assert_equal [ false, true ], outcomes.sort_by { it ? 1 : 0 }
    end
  end

  private
    BATCH = {
      "source" => "First Harbor card", "feed_entries" => [
        { "date" => "2025-03-04", "description" => "Café", "money_out" => "4.50", "external_id" => "TX-1", "metadata" => { "line" => "3/4,Café,4.50", "tags" => [ 1, nil ] } },
        { "date" => "2025-03-05", "description" => "Payment", "money_in" => "20.00" }
      ]
    }

    def edit(change) = holocron("edit", "--book-id", studio, input: change)["edited"]

    def import(batch, account: :checking) = holocron("import", "--book-id", studio, "--account-id", id(account), input: batch)

    STATEMENT = { "date" => "2024-12-31", "reported_balance" => "59800.00", "source" => "First Harbor statement", "recorded_by" => "Test agent" }

    def reconcile(input, option = "--account-id", value = id(:checking)) = holocron("reconcile", "--book-id", studio, option, value.to_s, input:)
    def reconcile_error(input, *options) = error("reconcile", "--book-id", studio, *(options.presence || [ "--account-id", id(:checking) ]).map(&:to_s), input:)

    def studio = books(:studio).id.to_s
    def rental = books(:rental).id.to_s
    def id(account) = accounts(account).id.to_s

    def submission = {
      "date" => "2025-03-04", "description" => "Café hosting", "notes" => "Same as last month", "source" => "First Harbor", "external_id" => "TX-1",
      "source_record" => " 2025-03-04,TX-1,\"ACH HOST CO\",-12.50", "recorded_by" => "owner@example.com",
      "postings" => [ { "account_id" => accounts(:hosting).id, "debit" => "12.50" }, { "account_id" => accounts(:checking).id, "credit" => "12.50", "description" => "ACH" } ]
    }

    # Separate processes can't see this test's uncommitted records, only the fixtures.
    def with_copied_database
      Dir.mktmpdir do |directory|
        system "sqlite3", Book.connection_db_config.database, ".backup #{directory}/copy.sqlite3", exception: true
        yield "#{directory}/copy.sqlite3"
      end
    end

    def run_executable(*arguments, database: nil, environment: {}, **options)
      environment = { **environment, "DATABASE_URL" => "sqlite3:#{database}" } if database
      Open3.capture3(environment, Rails.root.join("bin/holocron").to_s, *arguments, **options)
    end

    def holocron(*arguments, input: nil)
      output, errors = StringIO.new, StringIO.new
      assert_equal 0, CommandLine.new(input: stdin(input), output:, errors:).run(arguments), errors.string
      JSON.parse(output.string)
    end

    def error(*arguments, input: nil)
      output, errors = StringIO.new, StringIO.new
      assert_equal 1, CommandLine.new(input: stdin(input), output:, errors:).run(arguments)
      assert_empty output.string
      JSON.parse(errors.string)
    end

    def stdin(input) = StringIO.new(input.is_a?(Hash) ? input.to_json : input.to_s)
end
