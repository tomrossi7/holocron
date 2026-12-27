require "test_helper"
require "open3"

class McpToolsTest < ActiveSupport::TestCase
  setup do
    post "2023-12-31", checking: 50_000_00, owner_capital: -50_000_00
    post "2024-01-10", checking: 9_700_00, processing_fees: 300_00, subscriptions: -10_000_00
    post "2024-02-10", hosting: 1_200_05, credit_card: -1_200_05
    post "2024-03-10", hosting: 800_00, checking: -800_00
    post "2024-04-10", checking: 100_00, hosting: -100_00
    post "2025-01-10", hosting: 7_00, checking: -7_00
    @studio, @rental = books(:studio).id, books(:rental).id
  end

  test "books lists each book with the dates it covers" do
    assert_equal [
      { "id" => @rental, "name" => "Rental", "entries" => 0, "first_entry" => nil, "last_entry" => nil, "sources" => [] },
      { "id" => @studio, "name" => "Studio", "entries" => 6, "first_entry" => "2023-12-31", "last_entry" => "2025-01-10", "sources" => [] }
    ], ask("books", book_id: nil)["books"]
  end

  test "accounts gives balances as of a date, except for revenue and expenses" do
    response = ask("accounts", as_of: "2024-03-31")
    accounts = response["accounts"].index_by { it["name"] }

    assert_equal [ "USD", "2024-03-31" ], response.values_at("currency", "as_of")
    assert_equal "2025-01-10", response["book"]["last_entry"]
    assert_equal [ "58900.00", "1200.05", "0.00" ], accounts.values_at("Checking", "Credit card", "Savings").pluck("balance")
    assert_not accounts["Hosting"].key?("balance")
    assert_not accounts["Subscriptions"].key?("balance")
  end

  test "income statement lists the largest amounts first" do
    response = ask("income_statement", from: "2024-01-01", to: "2024-12-31")

    assert_equal [ [ id(:subscriptions), "Subscriptions", "10000.00" ] ], response["revenue"].map { it.values_at("account_id", "account", "amount") }
    assert_equal [ [ "Hosting", "1900.05" ], [ "Processing fees", "300.00" ] ], response["expenses"].map { it.values_at("account", "amount") }
    assert_equal [ "10000.00", "2200.05", "7799.95" ], response.values_at("total_revenue", "total_expenses", "net_income")
  end

  test "balance sheet balances and separates earlier earnings" do
    response = ask("balance_sheet", as_of: "2025-01-31")

    assert_equal [ "58993.00", "1200.05", "57792.95" ], response.values_at("total_assets", "total_liabilities", "total_equity")
    assert_equal "58993.00", response["total_liabilities_and_equity"]
    assert_equal [ "7799.95", "-7.00" ], response.values_at("retained_earnings", "current_year_earnings")
  end

  test "balances default to the computer's date, not the date in UTC" do
    original, ENV["TZ"] = ENV["TZ"], "Pacific/Kiritimati"
    travel_to Time.new(2025, 1, 1, 2) do
      assert_equal "2025-01-01", ask("balance_sheet")["as_of"]
    end
  ensure
    ENV["TZ"] = original
  end

  test "entries show every posting as a debit or credit, with its account's id" do
    entry = ask("entries", from: "2024-01-01", to: "2024-01-31")["entries"].sole

    assert_equal "2024-01-10", entry["date"]
    assert_equal [
      { "account_id" => id(:checking), "account" => "Checking", "debit" => "9700.00" },
      { "account_id" => id(:processing_fees), "account" => "Processing fees", "debit" => "300.00" },
      { "account_id" => id(:subscriptions), "account" => "Subscriptions", "credit" => "10000.00" }
    ], entry["postings"].map { it.except("id") }
    assert_equal [ entry ], ask("entries", id: entry["id"])["entries"]
  end

  test "an account's totals cover every match, not only the page shown" do
    query = { account_id: id(:hosting), to: "2024-12-31", limit: 2 }
    first, last = ask("entries", **query), ask("entries", **query, offset: 2)

    [ first, last ].each do |page|
      assert_equal [ "2000.05", "100.00", "1900.05" ], page["account"].values_at("total_debits", "total_credits", "net_activity")
      assert_equal [ nil, "2024-12-31", 3 ], page.values_at("from", "to", "matching_entries")
    end
    assert_equal [ 2, nil ], [ first, last ].pluck("next_offset")
    assert_equal %w[ 2024-02-10 2024-03-10 2024-04-10 ], (first["entries"] + last["entries"]).pluck("date")
  end

  test "search ignores case and treats wildcards literally" do
    books(:studio).journal_entries.create!(date: "2024-05-01", description: "CAFÉ refund: 50% off", notes: "Ticket_9", recorded_by: users(:owner), postings_attributes: [
      { account: accounts(:checking), amount_cents: -1, description: "Wire 42" }, { account: accounts(:subscriptions), amount_cents: 1 }
    ])

    assert_equal [ 1, 1, 1, 1, 0 ], [ "50% OFF", "CAFÉ", "ticket_9", "wire 42", "Ticket%9" ].map { ask("entries", search: it)["matching_entries"] }
  end

  test "books, accounts and entries are found by id alone, and never across books" do
    books(:rental).update!(name: @studio.to_s)
    accounts(:savings).update!(name: id(:checking).to_s)
    response = ask("entries", account_id: id(:checking))
    entry = response["entries"].first["id"]

    assert_equal [ "Studio", "Checking" ], [ response["book"]["name"], response["account"]["name"] ]
    assert_match "No account in this book", refused("entries", book_id: @rental, account_id: id(:checking))
    assert_match "No book has the id 0", refused("accounts", book_id: 0)
    assert_equal [ 1, 0 ], [ @studio, @rental ].map { ask("entries", book_id: it, id: entry)["matching_entries"] }
    [ { book_id: "Studio" }, { book_id: @studio.to_s }, { account_id: "Checking" }, { account_id: id(:checking).to_s } ].each do
      assert_match "Invalid arguments", refused("entries", **it)
    end
  end

  test "no tool finds or lists a book outside those given" do
    only_studio = Answers.new(Book.where(id: @studio))

    assert_equal [ "Studio" ], ask("books", book_id: nil, answers: only_studio)["books"].pluck("name")
    year = { from: "2024-01-01", to: "2024-12-31" }
    { "accounts" => {}, "entries" => {}, "income_statement" => year, "balance_sheet" => {}, "feed_entries" => {}, "reconciliations" => {},
      "post" => submission, "edit" => { id: 1, version: 0, voided: true } }.each do |tool, arguments|
      assert_match "No book has the id", refused(tool, book_id: @rental, answers: only_studio, **arguments), tool
    end
    assert_equal McpTools::TOOLS.values.flatten.map(&:tool_name) - [ "books" ], [ "accounts", "entries", "income_statement", "balance_sheet", "feed_entries", "reconciliations", "post", "edit" ]
  end

  test "a voided entry is shown only by its id, and never counted" do
    entry = post("2026-01-01", checking: 9_00, hosting: -9_00)
    edit(entry, voided: true)

    account = { account_id: id(:checking), from: "2026-01-01" }
    [ account, { **account, unmatched: true }, { **account, id: entry.id } ].each { assert_equal "0.00", ask("entries", **it)["account"]["net_activity"] }
    assert_equal [ 0, 0 ], [ account, { **account, unmatched: true } ].map { ask("entries", **it)["matching_entries"] }
    assert ask("entries", id: entry.id)["entries"].sole["voided"]
    assert_equal [ 6, "2025-01-10" ], ask("books", book_id: nil)["books"].last.values_at("entries", "last_entry")
    assert_equal "2025-01-10", ask("accounts")["book"]["last_entry"]
  end

  test "a posted entry reads back with everything that was recorded, and its source is listed even once it's voided" do
    posted = ask("post", **submission)["posted"]

    assert_equal submission.deep_stringify_keys, posted.except("id", "version").merge("postings" => posted["postings"].map { it.except("id", "account") })
    assert_equal posted, ask("entries", id: posted["id"])["entries"].sole
    ask("edit", **posted.slice("id", "version"), voided: true)
    assert_equal [ "First Harbor" ], ask("books", book_id: nil)["books"].last["sources"]
  end

  test "a repeated post shows the entry that already exists" do
    posted = ask("post", **submission)["posted"]
    without_id = submission.except(:external_id)

    repeated = JSON.parse(refused("post", **submission))
    assert_equal posted, repeated["recorded_as"]
    assert_match "external_id is already recorded for this source", repeated["error"]
    assert_equal [ posted ], JSON.parse(refused("post", **without_id))["similar_entries"]
    assert_not_equal posted["id"], ask("post", **without_id, distinct_from: [ posted["id"] ])["posted"]["id"]
  end

  test "mistakes in a submission are explained, and nothing is posted" do
    hosting, checking = submission[:postings]
    {
      { postings: [ hosting, { **checking, credit: "12.00" } ] } => "Postings must balance",
      { postings: [ hosting, { **checking, credit: 12.5 } ] } => "Invalid arguments",
      { postings: [ hosting, { **checking, credit: "12.5" } ] } => "text with two decimals",
      { postings: [ hosting, { **checking, debit: "12.50" } ] } => "either a debit or a credit",
      { postings: [ hosting, { **checking, account_id: 0 } ] } => "No account in this book has the id 0",
      { postings: [ hosting, { **checking, account_id: id(:rent) } ] } => "No account in this book",
      { postings: [ hosting, { **checking, account_id: id(:checking).to_s } ] } => "Invalid arguments",
      { postings: [ hosting, { **checking, account_id: id(:checking).to_f } ] } => "account_id must be a whole number",
      { postings: [ hosting, checking.except(:account_id) ] } => "Invalid arguments",
      { postings: [ hosting, { **checking, account: "Checking" } ] } => "Invalid arguments",
      { postings: [ hosting, { **checking, description: "ACH\0HOST" } ] } => "without null characters",
      { postings: [ { **hosting, debit: "0.00" }, { **checking, credit: "0.00" } ] } => "Amounts are positive",
      { postings: hosting } => "Invalid arguments",
      { source_record: "ACH\0HOST" } => "null character",
      { source_record: { line: 1 } } => "Invalid arguments",
      { distinct_from: 1 } => "Invalid arguments",
      { distinct_from: [ 1.0 ] } => "must be a list of entry ids",
      { date: "3/4/2025" } => "YYYY-MM-DD",
      { memo: "Oops" } => "Invalid arguments",
      { recorded_by: users(:bookkeeper).email_address } => "Invalid arguments"
    }.each do |change, message|
      assert_no_difference(-> { JournalEntry.count }) { assert_match message, refused("post", **submission, **change), change.to_s }
    end
  end

  test "an entry is posted and corrected for the signed-in user, using only the answer that showed it" do
    posted = ask("post", **submission)["posted"]
    hosting, checking = posted["postings"].map { it.slice("id", "account_id", "debit", "credit") }
    change = { **posted.slice("id", "version"), notes: "Interest is 2.50 of it",
      postings: [ { **hosting, "debit" => "10.00" }, checking, { account_id: id(:interest), debit: "2.50" } ] }
    edited = ask("edit", **change)["edited"]

    assert_equal [ 1, *submission.values_at(:date, :source_record) ], edited.values_at("version", "date", "source_record")
    assert_equal [ users(:owner) ] * 2, JournalEntry.find(posted["id"]).then { [ it.recorded_by, it.edited_by ] }
    assert_equal [ { **posted["postings"].first, "debit" => "10.00" }, posted["postings"].last ], edited["postings"].first(2)
    assert_equal edited, ask("entries", id: posted["id"])["entries"].sole

    stale = JSON.parse(refused("edit", **change))
    assert_match "at version 1, not 0", stale["error"]
    assert_equal edited, stale["entry"]
    assert_equal edited, JSON.parse(refused("post", **submission))["recorded_as"]
    assert_match "No journal entry in this book", refused("edit", book_id: @rental, **change.except(:postings))
  end

  test "mistakes in an edit are explained, and nothing changes" do
    entry = post("2025-03-04", hosting: 4_50, checking: -4_50)
    shown = ask("entries", id: entry.id)["entries"].sole["postings"]
    hosting, checking = shown.map { it.except("account") }
    other = JournalEntry.first.posting_ids.first
    {
      { postings: shown } => "Invalid arguments",
      { postings: [ hosting, { **checking, "credit" => "4.00" } ] } => "Postings must balance",
      { postings: [ hosting, { **checking, "id" => hosting["id"] } ] } => "only once",
      { postings: [ hosting, { **checking, "id" => other } ] } => "one of this entry's",
      { postings: [ hosting, { **checking, "id" => "7" } ] } => "Invalid arguments",
      { postings: [ hosting, { **checking, "id" => checking["id"].to_f } ] } => "whole number",
      { description: " " } => "Description can't be blank",
      { date: "2025-02-30" } => "real date",
      { voided: "yes" } => "Invalid arguments",
      { voided: true, version: nil } => "Missing required arguments",
      { voided: true, version: 0.0 } => "whole numbers",
      { source: "Bayside" } => "Invalid arguments",
      { description: "Changed", edited_by: users(:bookkeeper).email_address } => "Invalid arguments",
      {} => "Say what to change"
    }.each do |change, message|
      assert_no_changes(-> { [ entry.reload.attributes, entry.postings.map(&:attributes) ] }) do
        assert_match message, refused("edit", id: entry.id, version: 0, **change), change.to_s
      end
    end
  end

  test "the same transaction posted at once from separate processes is recorded once, with or without an id" do
    script = 'puts Answers.new(Book.all).post(**JSON.parse(STDIN.read, symbolize_names: true), date: Date.new(2025, 3, 4), user: User.first).key?(:posted)'
    [ submission, submission.except(:external_id) ].each do |entry|
      Dir.mktmpdir do |directory|
        system "sqlite3", Book.connection_db_config.database, ".backup #{directory}/copy.sqlite3", exception: true
        environment = { "DATABASE_URL" => "sqlite3:#{directory}/copy.sqlite3" }
        results = 4.times.map { Thread.new { Open3.capture3(environment, "bin/rails", "runner", script, stdin_data: { book_id: @studio, **entry.except(:date) }.to_json, chdir: Rails.root.to_s) } }.map(&:value)

        assert_equal 1, results.count { |output, _, status| status.success? && output.strip == "true" }, results.to_s
        assert_equal 3, results.count { |_, errors, _| errors.match?(/already recorded|similar/i) }, results.to_s
      end
    end
  end

  test "feed entries can be filtered and paged, show metadata only on request, and never cross books" do
    import = feed(:checking, { date: "2025-03-04", description: "Café", amount_cents: -4_50, external_id: "TX-1", metadata: { "line" => "3/4,Café,4.50" } },
      { date: "2025-03-05", description: "Payment", amount_cents: 20_00 })

    assert_equal [ "Payment" ], ask("feed_entries", search: "PAY")["feed_entries"].pluck("description")
    assert_equal [ "Café" ], ask("feed_entries", to: "2025-03-04")["feed_entries"].pluck("description")
    page = ask("feed_entries", account_id: id(:checking), limit: 1)
    assert_equal [ 1, 2, 1, "20.00", "4.50" ], [ page["feed_entries"].size, *page.values_at("matching_entries", "next_offset"), *page["account"].values_at("money_in", "money_out") ]
    assert_equal({ "id" => import.entries.first.id, "account_id" => id(:checking), "account" => "Checking", "date" => "2025-03-04", "description" => "Café",
      "money_out" => "4.50", "source" => "First Harbor", "external_id" => "TX-1", "import_id" => import.id }, page["feed_entries"].sole)
    assert_equal [ { "line" => "3/4,Café,4.50" }, nil ], ask("feed_entries", metadata: true)["feed_entries"].pluck("metadata")
    assert_equal 0, ask("feed_entries", book_id: @rental)["matching_entries"]
    assert_equal 0, ask("feed_entries", book_id: @rental, id: page["feed_entries"].sole["id"])["matching_entries"]
    assert_equal [ [], [ "First Harbor" ] ], ask("books", book_id: nil)["books"].pluck("sources")
  end

  test "a match shows on both sides, and leaves both unmatched lists" do
    posting = post("2025-03-04", hosting: 12_50, checking: -12_50).postings.last
    feed_entry = feed(:checking, { date: "2025-03-07", description: "ACH HOST CO", amount_cents: -12_50 }).entries.sole
    unmatched = -> {
      entries, feed = [ "entries", "feed_entries" ].map { ask(it, account_id: id(:checking), unmatched: true, from: "2025-01-01") }
      [ entries["entries"].size, entries["account"]["total_credits"], feed["matching_entries"] ]
    }
    assert_equal [ 2, "19.50", 1 ], unmatched.call

    assert feed_entry.match(posting)
    assert_equal [ 1, "7.00", 0 ], unmatched.call
    assert_equal [ posting.id, posting.journal_entry_id ], ask("feed_entries", id: feed_entry.id)["feed_entries"].sole.values_at("posting_id", "entry_id")
    assert_equal [ nil, feed_entry.id ], ask("entries", id: posting.journal_entry_id)["entries"].sole["postings"].pluck("feed_entry_id")
  end

  test "entries can be limited to what's in a reconciliation, or in none" do
    january = reconcile("2024-01-31", 59_700_00, all_except: []).id
    checking = { account_id: id(:checking) }

    accepted, left = ask("entries", reconciliation_id: january), ask("entries", **checking, unreconciled: true)
    assert_equal [ [ 2, "59700.00" ], [ 3, "-707.00" ] ], [ accepted, left ].map { [ it["matching_entries"], it["account"]["net_activity"] ] }
    assert_equal({ "id" => january, "version" => 0 }, accepted["reconciliation"])
    assert_equal january, accepted["entries"].first["postings"].find { it["account"] == "Checking" }["reconciliation_id"]
    assert_equal 2, ask("entries", reconciliation_id: january, unmatched: true)["matching_entries"]
    [ [ "entries", { reconciliation_id: january } ], [ "reconciliations", { id: january } ] ].each do |tool, arguments|
      assert_match "#{id(:checking)}, Checking", refused(tool, account_id: id(:savings), **arguments)
    end
    assert_match "not both", refused("entries", **checking, unreconciled: true, reconciliation_id: january)
    assert_match "No reconciliation in this book", refused("entries", book_id: @rental, reconciliation_id: january)
  end

  test "filters that need an account say so, and which accounts sources report on" do
    assert_match "unmatched needs account_id", refused("entries", unmatched: true)
    assert_match "unreconciled needs account_id", refused("entries", unreconciled: true)
    [ :unmatched, :unreconciled ].each do |filter|
      answer = JSON.parse(refused("entries", account_id: id(:hosting), filter => true))
      assert_match "asset or a liability", answer["error"]
      assert_includes answer["accounts"], { "id" => id(:checking), "name" => "Checking" }
    end
  end

  test "a reconciliation lists what was outstanding, and which one accepted it later" do
    postings = accounts(:checking).postings.order(:id).to_h { [ it.id, 0 ] }.to_a
    december = reconcile("2024-12-31", 59_800_00, postings: postings.first(2).to_h)
    january = reconcile("2025-01-31", 59_800_00, postings: postings[2, 1].to_h)

    listed = ask("reconciliations", account_id: id(:checking))
    assert_equal [ 2, [ december.id, january.id ] ], [ listed["matching_reconciliations"], listed["reconciliations"].pluck("id") ]
    assert_equal [ id(:checking), "Checking", "2024-12-31", "59800.00", "59700.00", "100.00", "59000.00", 2, { "postings" => 2, "total" => "-700.00" } ],
      listed["reconciliations"].first.values_at("account_id", "account", "date", "reported_balance", "accepted_balance", "difference", "book_balance", "postings", "outstanding")

    response = ask("reconciliations", id: december.id, limit: 1)
    assert_equal [ 2, 1 ], response.values_at("matching_postings", "next_offset")
    assert_equal({ "id" => january.id, "date" => "2025-01-31" }, response["outstanding"].sole["accepted_in"])
    assert_equal id(:checking), response["outstanding"].sole["posting"]["account_id"]
    assert_not ask("reconciliations", id: december.id, offset: 1)["outstanding"].sole.key?("accepted_in")
  end

  test "mistakes are explained before anything reaches the database" do
    {
      [ "income_statement", { from: "2024-12-31", to: "2024-01-01" } ] => "from is after to",
      [ "accounts", { as_of: "2024-02-30" } ] => "as_of must be a real date",
      [ "balance_sheet", { as_of: "24-02-29" } ] => "YYYY-MM-DD",
      [ "entries", { search: "zebra\u0000x" } ] => "search can't contain a null character",
      [ "entries", { offset: 10**30 } ] => "Invalid arguments",
      [ "entries", { search: "z" * 60_000 } ] => "Invalid arguments",
      [ "entries", { limit: 0 } ] => "Invalid arguments"
    }.each { |(tool, arguments), message| assert_match message, refused(tool, **arguments) }
  end

  private
    def submission = {
      date: "2025-03-04", description: "Café hosting", notes: "Same as last month", source: "First Harbor", external_id: "TX-1",
      source_record: " 2025-03-04,TX-1,\"ACH HOST CO\",-12.50",
      postings: [ { account_id: id(:hosting), debit: "12.50" }, { account_id: id(:checking), credit: "12.50", description: "ACH" } ]
    }

    def id(account) = accounts(account).id

    def feed(account, *entries) = FeedImport.new(accounts(account), source: "First Harbor", entries:).tap { assert it.save, it.problems.to_s }

    def reconcile(date, reported_balance_cents, **chosen)
      Reconciliation.new(account: accounts(:checking), date:, reported_balance_cents:, source: "First Harbor statement", recorded_by: "Test agent").tap { assert it.record(**chosen), it.errors.full_messages.to_s }
    end

    def ask(tool, **) = JSON.parse(call(tool, **))
    def refused(tool, **) = call(tool, error: true, **)

    def call(name, error: false, book_id: @studio, answers: Answers.new(Book.all), **arguments)
      server = MCP::Server.new(tools: McpTools::TOOLS.values.flatten, server_context: { answers:, user: users(:owner) })
      answer = JSON.parse(server.handle_json({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: { book_id:, **arguments }.compact } }.to_json))

      assert_equal error, answer.dig("result", "isError"), answer.to_json
      answer.dig("result", "content").sole["text"]
    end
end
