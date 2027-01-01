require "test_helper"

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

  test "balance sheet balances" do
    response = ask("balance_sheet", as_of: "2025-01-31")

    assert_equal [ "58993.00", "58993.00" ], response.values_at("total_assets", "total_liabilities_and_equity")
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
    [ { book_id: "Studio" }, { book_id: @studio.to_s }, { account_id: "Checking" }, { account_id: id(:checking).to_s } ].each { refused("entries", **it) }
  end

  test "no tool finds or lists a book outside those given" do
    only_studio = Answers.new(Book.where(id: @studio), users(:owner))

    assert_equal [ "Studio" ], ask("books", book_id: nil, answers: only_studio)["books"].pluck("name")
    required = { "income_statement" => { from: "2024-01-01", to: "2024-12-31" }, "post" => submission, "edit" => { id: 1, version: 0, voided: true },
      "import" => { account_id: id(:checking), source: "First Harbor", rows: [ coffee ] }, "match" => { feed_entry: report, posting_id: 1 },
      "unmatch" => { feed_entry_id: 1, posting_id: 1 }, "edit_feed_entry" => { id: 1, version: 0, delete: true },
      "add_account" => { name: "Travel", kind: "expense" }, "edit_account" => { id: 1, delete: true },
      "record_reported_balance" => { account_id: id(:checking), date: "2024-01-31", reported_balance: "0.00", source: "Statement" },
      "edit_reported_balance" => { id: 1, version: 0, delete: true } }
    (McpTools::TOOLS.values.flatten.map(&:tool_name) - [ "books" ]).each do |tool|
      assert_match "No book has the id", refused(tool, book_id: @rental, answers: only_studio, **required.fetch(tool, {})), tool
    end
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
      { postings: [ hosting, { **checking, credit: "12.5" } ] } => "text with two decimals",
      { postings: [ hosting, { **checking, credit: "0.00" } ] } => "positive text with two decimals",
      { postings: [ hosting, { **checking, credit: "-12.50" } ] } => "positive text with two decimals",
      { postings: [ hosting, { **checking, debit: "12.50" } ] } => "either a debit or a credit",
      { postings: [ hosting, { **checking, account_id: 0 } ] } => "No account in this book has the id 0",
      { postings: [ hosting, { **checking, account_id: id(:rent) } ] } => "No account in this book",
      { postings: [ hosting, { **checking, account_id: id(:checking).to_f } ] } => "account_id must be a whole number",
      { postings: [ hosting, { **checking, description: "ACH\0HOST" } ] } => "description can't contain a null character",
      { distinct_from: [ 1.0 ] } => "must be a list of entry ids",
      { date: "3/4/2025" } => "YYYY-MM-DD"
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
    hosting, checking = ask("entries", id: entry.id)["entries"].sole["postings"].map { it.except("account") }
    other = JournalEntry.first.posting_ids.first
    {
      { postings: [ hosting, { **checking, "credit" => "4.00" } ] } => "Postings must balance",
      { postings: [ hosting, { **checking, "id" => hosting["id"] } ] } => "only once",
      { postings: [ hosting, { **checking, "id" => other } ] } => "one of this entry's",
      { postings: [ hosting, { **checking, "id" => checking["id"].to_f } ] } => "whole number",
      { voided: true, version: 0.0 } => "whole numbers",
      {} => "Say what to change"
    }.each do |change, message|
      assert_no_changes(-> { [ entry.reload.attributes, entry.postings.map(&:attributes) ] }) do
        assert_match message, refused("edit", id: entry.id, version: 0, **change), change.to_s
      end
    end
  end

  # Answers relies on the mcp gem to refuse whatever a tool's schema doesn't allow.
  test "what a tool's schema doesn't allow is refused before Answers sees it" do
    entry = post("2025-03-04", hosting: 4_50, checking: -4_50)
    shown = ask("entries", id: entry.id)["entries"].sole["postings"]
    hosting, checking = submission[:postings]
    assert_no_changes(-> { [ JournalEntry.count, entry.reload.attributes ] }) do
      [
        [ "post", { **submission, recorded_by: users(:bookkeeper).email_address } ],
        [ "post", { **submission, memo: "Oops" } ],
        [ "post", { **submission, postings: [ hosting, { **checking, account: "Checking" } ] } ],
        [ "post", { **submission, postings: [ hosting, { **checking, credit: 12.5 } ] } ],
        [ "edit", { id: entry.id, version: 0, postings: shown } ],
        [ "edit", { id: entry.id, version: 0, source: "Bayside" } ],
        [ "edit", { id: entry.id, version: 0, description: "Changed", edited_by: users(:bookkeeper).email_address } ],
        [ "edit", { id: entry.id, version: 0, voided: "yes" } ],
        [ "import", { account_id: id(:checking), source: "First Harbor", rows: [ coffee ] * 501 } ],
        [ "import", { account_id: id(:checking), source: "First Harbor", rows: [ coffee(amount: "4.50") ] } ],
        [ "match", { feed_entry: report(import_id: "1"), posting_id: entry.posting_ids.last } ],
        [ "edit_feed_entry", { id: 1, version: 0, source: "Bayside" } ],
        [ "add_account", { name: "Travel", kind: "cost" } ],
        [ "edit_account", { id: id(:hosting), kind: "asset" } ],
        [ "record_reported_balance", { account_id: id(:checking), date: "2024-01-31", reported_balance: "0.00", source: "Statement", recorded_by: users(:bookkeeper).email_address } ],
        [ "edit_reported_balance", { id: 1, version: 0, account_id: id(:savings) } ],
        [ "entries", { offset: 10**30 } ],
        [ "entries", { search: "z" * 60_000 } ]
      ].each { |tool, arguments| refused(tool, **arguments) }
    end
  end

  test "feed entries can be filtered and paged, show metadata only on request, and never cross books" do
    import = feed(:checking, { date: "2025-03-04", description: "Café", amount_cents: -4_50, external_id: "TX-1", metadata: { "line" => "3/4,Café,4.50" } },
      { date: "2025-03-05", description: "Payment", amount_cents: 20_00 })

    assert_equal [ "Payment" ], ask("feed_entries", search: "PAY")["feed_entries"].pluck("description")
    assert_equal [ "Café" ], ask("feed_entries", to: "2025-03-04")["feed_entries"].pluck("description")
    page = ask("feed_entries", account_id: id(:checking), limit: 1)
    assert_equal [ 1, 2, 1, "20.00", "4.50" ], [ page["feed_entries"].size, *page.values_at("matching_entries", "next_offset"), *page["account"].values_at("money_in", "money_out") ]
    assert_equal({ "id" => import.entries.first.id, "version" => 0, "account_id" => id(:checking), "account" => "Checking", "date" => "2025-03-04", "description" => "Café",
      "money_out" => "4.50", "source" => "First Harbor", "external_id" => "TX-1" }, page["feed_entries"].sole)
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

  test "an import adds only what's new, and answers with what to check against the source" do
    statement = { account_id: id(:checking), source: "First Harbor" }
    rows = [ coffee, coffee, { date: "2025-03-05", description: "Refund", money_in: "20.00", external_id: "TX-2", metadata: { line: "3/5,Refund,20.00" } } ]

    imported = ask("import", **statement, rows:)["imported"]
    assert_equal({ "rows" => 3, "added" => 3, "already_stored" => 0, "money_in" => "20.00", "money_out" => "9.00" }, imported)
    assert_equal({ "rows" => 4, "added" => 1, "already_stored" => 3, "money_in" => "20.00", "money_out" => "13.50" },
      ask("import", **statement, rows: [ *rows, coffee(date: "2025-03-06") ])["imported"])
    assert_equal [ nil, nil, { "line" => "3/5,Refund,20.00" }, nil ], ask("feed_entries", metadata: true)["feed_entries"].pluck("metadata")
  end

  test "a doubtful import adds nothing, and shows what's stored beside each row in doubt" do
    stored = feed(:checking, { date: "2025-03-04", description: "Coffee", amount_cents: -4_50, external_id: "TX-1" }).entries.sole
    rows = [ coffee(date: "2025-03-05"), coffee(external_id: "TX-1", money_out: "5.00") ]

    answer = assert_no_difference(-> { FeedEntry.count }) { JSON.parse(refused("import", account_id: id(:checking), source: "First Harbor", rows:)) }
    assert_equal [ { "row" => 1, "problem" => "changed", "sent" => rows.last.stringify_keys, "stored" => [ ask("feed_entries", id: stored.id)["feed_entries"].sole ] } ], answer["problems"]
    assert_equal [ "changed" ], answer["help"].keys
  end

  test "post records an entry and its match together, whether the feed entry is stored or new" do
    stored = feed(:checking, { date: "2025-03-07", description: "COFFEE", amount_cents: -4_50 }).entries.sole

    [ [ "4.50", { id: stored.id } ], [ "7.25", report(money_out: "7.25", description: "Ferry") ] ].each do |amount, feed_entry|
      answer = ask("post", **paid(amount), feed_entry:)
      posting = answer["posted"]["postings"].last

      assert_equal [ posting["feed_entry_id"], posting["id"], answer["posted"]["id"], amount ], answer["feed_entry"].values_at("id", "posting_id", "entry_id", "money_out")
      assert_equal answer["feed_entry"], ask("feed_entries", id: posting["feed_entry_id"])["feed_entries"].sole
    end
    assert_equal [ stored.id, "Ferry" ], [ FeedEntry.first.id, FeedEntry.last.description ]
    assert_equal [ nil ], JournalEntry.last(2).map(&:source).uniq
  end

  test "repeating a post with a feed entry is refused for being matched, and shows the entry" do
    first = ask("post", **paid, feed_entry: report)

    [ report, { id: first["feed_entry"]["id"] } ].each do |feed_entry|
      repeated = assert_no_changes(-> { [ JournalEntry.count, FeedEntry.count ] }) { JSON.parse(refused("post", **paid, feed_entry:)) }

      assert_match "already matched", repeated["error"]
      assert_equal first.values_at("posted", "feed_entry"), repeated.values_at("recorded_as", "feed_entry")
    end
  end

  test "a refused post leaves nothing behind, and shows only a feed entry that was already stored" do
    post "2025-03-04", hosting: 9_00, checking: -9_00
    stored = feed(:checking, { date: "2025-03-07", description: "COFFEE", amount_cents: -4_50 }).entries.sole
    refusals = [
      [ paid("5.00"), report(description: "Ferry"), "exactly one posting", false ],
      [ paid("5.00"), { id: stored.id }, "exactly one posting", true ],
      [ paid("9.00"), report(money_out: "9.00"), "Similar entries exist", false ]
    ]

    refusals.each do |entry, feed_entry, message, shown|
      answer = assert_no_changes(-> { [ JournalEntry.count, FeedEntry.count, stored.reload.posting_id ] }) { JSON.parse(refused("post", **entry, feed_entry:)) }

      assert_match message, answer["error"]
      assert_equal shown, answer.key?("feed_entry")
    end
  end

  test "match ties a posting to a feed entry, stored or new, and repeating it changes nothing" do
    stored = feed(:checking, { date: "2025-03-07", description: "COFFEE", amount_cents: -4_50 }).entries.sole
    coffee, ferry = [ 4_50, 7_25 ].map { post("2025-03-04", hosting: it, checking: -it).postings.last.id }

    [ [ coffee, { id: stored.id } ], [ ferry, report(money_out: "7.25") ] ].each do |posting_id, feed_entry|
      first, again = Array.new(2) { ask("match", feed_entry:, posting_id:)["matched"] }

      assert_equal [ posting_id, 1 ], first.values_at("posting_id", "version")
      assert_equal first, again
    end
    assert_equal 2, FeedEntry.count
  end

  test "a refused match leaves nothing behind, and shows the posting's entry" do
    posting = post("2025-03-04", hosting: 5_00, checking: -5_00).postings.last

    answer = assert_no_difference(-> { FeedEntry.count }) { JSON.parse(refused("match", feed_entry: report, posting_id: posting.id)) }
    assert_match "exactly the same amount", answer["error"]
    assert_equal [ posting.journal_entry_id, false ], [ answer["entry"]["id"], answer.key?("feed_entry") ]
  end

  test "a report that fits more than one stored feed entry is refused until an id says which" do
    ask("import", account_id: id(:checking), source: "First Harbor", rows: [ coffee, coffee ])
    first, second = FeedEntry.ids

    assert_equal [ first, second ], JSON.parse(refused("post", **paid, feed_entry: report))["feed_entries"].pluck("id")
    posting = ask("post", **paid, feed_entry: { id: second })["posted"]["postings"].last["id"]
    assert_equal [ nil, posting ], JSON.parse(refused("match", feed_entry: report, posting_id: posting))["feed_entries"].pluck("posting_id")
  end

  test "a feed entry is corrected or deleted only once it's unmatched, at the version it was read" do
    matched = ask("post", **paid, feed_entry: report)["feed_entry"]
    other = post("2025-03-04", hosting: 6_00, checking: -6_00).postings.last.id
    correction = { id: matched["id"], money_out: "4.75", description: "Coffee and tip", metadata: { tip: "0.25" } }

    assert_match "unmatch it first", refused("edit_feed_entry", version: matched["version"], **correction)
    matched = ask("edit_feed_entry", id: matched["id"], version: matched["version"], metadata: { cardholder: "Ana" })["edited"].except("metadata")
    assert_match "matched to another posting", refused("unmatch", feed_entry_id: matched["id"], posting_id: other)
    unmatched = ask("unmatch", feed_entry_id: matched["id"], posting_id: matched["posting_id"])["unmatched"]
    assert_equal matched.except("posting_id", "entry_id", "version"), unmatched.except("version")

    stale = JSON.parse(refused("edit_feed_entry", version: matched["version"], **correction))
    assert_match "at version #{unmatched["version"]}, not #{matched["version"]}", stale["error"]
    edited = ask("edit_feed_entry", version: unmatched["version"], **correction)["edited"]
    assert_equal({ **unmatched, "version" => unmatched["version"] + 1, "money_out" => "4.75", "description" => "Coffee and tip", "metadata" => { "cardholder" => "Ana", "tip" => "0.25" } }, edited)

    assert_match "delete alone", refused("edit_feed_entry", id: edited["id"], version: edited["version"], delete: true, description: "Tea")
    assert_match "delete alone", refused("edit_feed_entry", id: edited["id"], version: edited["version"])
    assert_equal edited, ask("edit_feed_entry", id: edited["id"], version: edited["version"], delete: true)["deleted"]
    assert_equal 0, ask("feed_entries")["matching_entries"]
  end

  test "an added account comes back beside the others of its kind, and a name that's taken shows which account has it" do
    added = ask("add_account", name: " Bank  fees ", kind: "expense")

    assert_equal({ "name" => "Bank fees", "kind" => "expense" }, added["added"].except("id"))
    others = added["others_of_its_kind"].pluck("name")
    assert_includes others, "Hosting"
    assert_empty others & [ "Bank fees", "Checking" ]
    taken = JSON.parse(refused("add_account", name: "bank FEES", kind: "asset"))
    assert_match "Nothing was added. Name is taken", taken["error"]
    assert_equal added["added"], taken["taken_by"]
    assert_match "can't be blank", refused("add_account", name: " ", kind: "asset")
  end

  test "an account is renamed, but never to a name that's taken" do
    hosting = { "id" => id(:hosting), "name" => "Hosting", "kind" => "expense" }

    assert_equal({ **hosting, "name" => "Web hosting", "renamed_from" => "Hosting" }, ask("edit_account", id: id(:hosting), name: "Web hosting")["renamed"])
    assert_equal "Web hosting", ask("entries", account_id: id(:hosting))["account"]["name"]
    taken = JSON.parse(refused("edit_account", id: id(:hosting), name: "INTEREST"))
    assert_equal [ { **hosting, "name" => "Web hosting" }, id(:interest) ], [ taken["account"], taken["taken_by"]["id"] ]
    assert_equal "WEB HOSTING", ask("edit_account", id: id(:hosting), name: "WEB HOSTING")["renamed"]["name"]
    assert_match "No account in this book", refused("edit_account", id: id(:rental_checking), name: "Operating")
    assert_match "not both", refused("edit_account", id: id(:hosting), name: "Servers", delete: true)
    assert_match "not both", refused("edit_account", id: id(:hosting))
  end

  test "an account is deleted only while nothing uses it, and a refusal says what does" do
    voided = post("2025-03-04", savings: 5_00, checking: -5_00)
    edit voided, voided: true

    assert_equal "Depreciation", ask("edit_account", id: id(:depreciation), delete: true)["deleted"]["name"]
    assert_not_includes ask("accounts")["accounts"].pluck("name"), "Depreciation"
    in_use = JSON.parse(refused("edit_account", id: id(:savings), delete: true))
    assert_match "Nothing was deleted", in_use["error"]
    assert_equal [ { "postings" => 1, "feed_entries" => 0, "reported_balances" => 0 }, [ voided.id ], "Savings" ], in_use.values_at("used_by", "voided_entries").push(in_use["account"]["name"])
  end

  test "mistakes in what a source reported are explained, and nothing is stored" do
    statement = { account_id: id(:checking), source: "First Harbor" }
    posting = post("2025-03-04", hosting: 4_50, checking: -4_50).postings.last.id
    stored = feed(:credit_card, { date: "2025-03-04", description: "Coffee", amount_cents: -4_50 }).entries.sole.id
    {
      [ "import", { **statement, rows: [ coffee(money_in: "4.50") ] } ] => "either money_in or money_out",
      [ "import", { **statement, rows: [ coffee.except(:money_out) ] } ] => "either money_in or money_out",
      [ "import", { **statement, rows: [ coffee(date: "3/4/2025") ] } ] => "date must be a real date as YYYY-MM-DD",
      [ "import", { **statement, rows: [ coffee(description: "CO\0FFEE") ] } ] => "description can't contain a null character",
      [ "import", { **statement, account_id: id(:hosting), rows: [ coffee ] } ] => "asset or a liability, because that's what sources report on\",\"accounts\"",
      [ "match", { feed_entry: { id: stored, **report }, posting_id: posting } ] => "either an id alone, or a report",
      [ "match", { feed_entry: coffee, posting_id: posting } ] => "either an id alone, or a report",
      [ "match", { feed_entry: report.except(:source), posting_id: posting } ] => "Source can't be blank",
      [ "match", { book_id: @rental, feed_entry: { id: stored }, posting_id: posting } ] => "No posting in this book",
      [ "unmatch", { book_id: @rental, feed_entry_id: stored, posting_id: posting } ] => "No feed entry in this book"
    }.each do |(tool, arguments), message|
      assert_no_changes(-> { FeedEntry.pluck(:id, :lock_version, :posting_id) }) { assert_match message, refused(tool, **arguments), [ tool, arguments ].to_s }
    end
  end

  test "filters that need an account say so, and which accounts sources report on" do
    assert_match "unmatched needs account_id", refused("entries", unmatched: true)
    answer = JSON.parse(refused("entries", account_id: id(:hosting), unmatched: true))
    assert_match "asset or a liability", answer["error"]
    assert_includes answer["accounts"], { "id" => id(:checking), "name" => "Checking" }
  end

  test "reported balances record as the signed-in user, accept zero and negative amounts, and compute differences live" do
    january = ask("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "59800.00",
      source: "First Harbor January", notes: "Check #104 for $100.00")["recorded"]
    zero = ask("record_reported_balance", account_id: id(:savings), date: "2024-01-31", reported_balance: "0.00", source: "First Harbor savings",
      answers: Answers.new(Book.all, users(:bookkeeper)))["recorded"]
    negative = ask("record_reported_balance", account_id: id(:credit_card), date: "2024-01-31", reported_balance: "-25.00", source: "Card statement")["recorded"]

    assert_equal [ id(:checking), "Checking", "2024-01-31", "59800.00", "59700.00", "100.00", "First Harbor January", "Check #104 for $100.00", 0 ],
      january.values_at("account_id", "account", "date", "reported_balance", "book_balance", "difference", "source", "notes", "version")
    assert_equal [ "0.00", "0.00", "-25.00", "-25.00" ], [ *zero.values_at("reported_balance", "difference"), *negative.values_at("reported_balance", "difference") ]
    assert_equal [ users(:owner), users(:bookkeeper) ], [ january, zero ].map { ReportedBalance.find(it["id"]).recorded_by }
    assert_not_includes january.to_json, users(:owner).email_address
    assert_empty january.keys & %w[ recorded_by recorded_by_id edited_at ]

    page = ask("reported_balances", limit: 2)
    assert_equal [ 3, 2 ], page.values_at("matching_reported_balances", "next_offset")
    assert_equal [ january ], ask("reported_balances", account_id: id(:checking))["reported_balances"]
    assert_equal [ january ], ask("reported_balances", id: january["id"])["reported_balances"]
    assert_equal 0, ask("reported_balances", book_id: @rental)["matching_reported_balances"]

    post "2024-01-20", checking: -50_00, hosting: 50_00
    assert_equal [ "59650.00", "150.00" ], ask("reported_balances", id: january["id"])["reported_balances"].sole.values_at("book_balance", "difference")
  end

  test "a reported balance is corrected or deleted at the version it was read, and never across books" do
    january = ask("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "59700.00",
      source: "First Harbor", notes: "Initial")["recorded"]

    edited = ask("edit_reported_balance", id: january["id"], version: 0, date: "2024-03-31", reported_balance: "58900.00", source: "First Harbor March", notes: "")["edited"]
    assert_equal [ 1, "2024-03-31", "58900.00", "58900.00", "0.00", "First Harbor March", false ],
      [ *edited.values_at("version", "date", "reported_balance", "book_balance", "difference", "source"), edited.key?("notes") ]
    assert edited["edited_at"]

    stale = JSON.parse(refused("edit_reported_balance", id: january["id"], version: 0, source: "Stale"))
    assert_match "at version 1, not 0", stale["error"]
    assert_equal edited, stale["reported_balance"]
    assert_match "No reported balance in this book", refused("edit_reported_balance", book_id: @rental, id: january["id"], version: 1, delete: true)
    assert_match "delete alone", refused("edit_reported_balance", id: january["id"], version: 1, delete: true, notes: "Oops")
    assert_match "delete alone", refused("edit_reported_balance", id: january["id"], version: 1)

    assert_equal edited, ask("edit_reported_balance", id: january["id"], version: 1, delete: true)["deleted"]
    assert_equal 0, ask("reported_balances")["matching_reported_balances"]
  end

  test "an edit that changes only the reported balance leaves source and notes as they were" do
    january = ask("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "59700.00",
      source: "First Harbor", notes: "Initial")["recorded"]

    edited = ask("edit_reported_balance", id: january["id"], version: 0, reported_balance: "59800.00")["edited"]
    assert_equal [ "59800.00", "100.00", "First Harbor", "Initial", "2024-01-31" ],
      edited.values_at("reported_balance", "difference", "source", "notes", "date")
  end

  test "deleting a reported balance with an outdated version is refused" do
    january = ask("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "59700.00", source: "First Harbor")["recorded"]
    edited = ask("edit_reported_balance", id: january["id"], version: 0, source: "First Harbor January")["edited"]

    stale = JSON.parse(refused("edit_reported_balance", id: january["id"], version: 0, delete: true))
    assert_match "at version 1, not 0", stale["error"]
    assert_equal edited, stale["reported_balance"]
    assert_equal [ edited ], ask("reported_balances", id: january["id"])["reported_balances"]
  end

  test "mistakes in recording or editing a reported balance are explained, and duplicates show what's stored" do
    january = ask("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "59700.00", source: "January")["recorded"]
    february = ask("record_reported_balance", account_id: id(:checking), date: "2024-02-29", reported_balance: "59700.00", source: "February")["recorded"]

    duplicate = JSON.parse(refused("record_reported_balance", account_id: id(:checking), date: "2024-01-31", reported_balance: "0.00", source: "Again"))
    assert_equal january, duplicate["existing"]
    assert_match "edit_reported_balance", duplicate["help"]

    collision = JSON.parse(refused("edit_reported_balance", id: february["id"], version: 0, date: "2024-01-31"))
    assert_equal january, collision["existing"]

    {
      [ "record_reported_balance", { account_id: id(:rental_checking), date: "2024-01-31", reported_balance: "0.00", source: "Statement" } ] => "No account in this book",
      [ "record_reported_balance", { account_id: id(:hosting), date: "2024-01-31", reported_balance: "0.00", source: "Statement" } ] => "asset or a liability",
      [ "record_reported_balance", { account_id: id(:checking), date: "2024-03-31", reported_balance: "12.5", source: "Statement" } ] => "text with two decimals",
      [ "record_reported_balance", { account_id: id(:checking), date: "2024-03-31", reported_balance: "+12.50", source: "Statement" } ] => "text with two decimals",
      [ "record_reported_balance", { account_id: id(:checking), date: "2024-03-31", reported_balance: "0.00", source: " " } ] => "Source can't be blank"
    }.each do |(tool, arguments), message|
      assert_no_difference(-> { ReportedBalance.count }) { assert_match message, refused(tool, **arguments), arguments.to_s }
    end
  end

  test "mistakes are explained before anything reaches the database" do
    {
      [ "income_statement", { from: "2024-12-31", to: "2024-01-01" } ] => "from is after to",
      [ "accounts", { as_of: "2024-02-30" } ] => "as_of must be a real date",
      [ "balance_sheet", { as_of: "24-02-29" } ] => "YYYY-MM-DD",
      [ "entries", { search: "zebra\u0000x" } ] => "search can't contain a null character"
    }.each { |(tool, arguments), message| assert_match message, refused(tool, **arguments) }
  end

  private
    def submission = {
      date: "2025-03-04", description: "Café hosting", notes: "Same as last month", source: "First Harbor", external_id: "TX-1",
      source_record: " 2025-03-04,TX-1,\"ACH HOST CO\",-12.50",
      postings: [ { account_id: id(:hosting), debit: "12.50" }, { account_id: id(:checking), credit: "12.50", description: "ACH" } ]
    }

    def coffee(**) = { date: "2025-03-04", description: "Coffee", money_out: "4.50", ** }
    def report(**) = { account_id: id(:checking), source: "First Harbor", **coffee(**) }

    def paid(amount = "4.50")
      { date: "2025-03-04", description: "Coffee", postings: [ { account_id: id(:hosting), debit: amount }, { account_id: id(:checking), credit: amount } ] }
    end

    def id(account) = accounts(account).id

    def feed(account, *entries) = FeedImport.new(accounts(account), source: "First Harbor", entries:).tap { assert it.save, it.problems.to_s }

    def ask(tool, **) = JSON.parse(call(tool, **))
    def refused(tool, **) = call(tool, error: true, **)

    def call(name, error: false, book_id: @studio, answers: Answers.new(Book.all, users(:owner)), **arguments)
      server = MCP::Server.new(tools: McpTools::TOOLS.values.flatten, server_context: { answers: })
      answer = JSON.parse(server.handle_json({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: { book_id:, **arguments }.compact } }.to_json))

      assert_equal error, answer.dig("result", "isError"), answer.to_json
      answer.dig("result", "content").sole["text"]
    end
end
