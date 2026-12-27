require "test_helper"

class McpToolsTest < ActiveSupport::TestCase
  setup do
    post "2024-01-10", checking: 9_700_00, processing_fees: 300_00, subscriptions: -10_000_00
    post "2024-02-10", hosting: 1_200_05, credit_card: -1_200_05
    post "2024-03-10", hosting: 800_00, checking: -800_00
    FeedImport.new(accounts(:checking), source: "First Harbor", entries: [
      { date: "2024-03-11", description: "Zebra Hosting", amount_cents: -800_00, metadata: { "line" => "3/11,ZEBRA,-800.00" } }
    ]).save
    @reconciliation = Reconciliation.new(account: accounts(:checking), date: "2024-01-31", reported_balance_cents: 9_700_00, source: "January statement", recorded_by: "Test agent")
    @reconciliation.record
  end

  test "each tool gives the answer the command line gives" do
    questions = {
      "books" => [ {}, [] ],
      "accounts" => [ { book: "Studio", as_of: "2024-02-29" }, %w[ --book Studio --as-of 2024-02-29 ] ],
      "entries" => [ { book: "Studio", account: "Checking", unreconciled: true, from: "2024-01-01", limit: 1 }, %w[ --book Studio --account Checking --unreconciled --from 2024-01-01 --limit 1 ] ],
      "income_statement" => [ { book: "Studio", from: "2024-01-01", to: "2024-12-31" }, %w[ --book Studio --from 2024-01-01 --to 2024-12-31 ] ],
      "balance_sheet" => [ { book: books(:studio).id.to_s }, [ "--book", books(:studio).id.to_s ] ],
      "feed_entries" => [ { book: "Studio", search: "zebra", metadata: true }, %w[ --book Studio --search zebra --metadata ] ],
      "reconciliations" => [ { book: "Studio", id: @reconciliation.id }, [ "--book", "Studio", "--id", @reconciliation.id.to_s ] ]
    }
    assert_equal questions.keys, McpTools::TOOLS["read"].map(&:tool_name)

    questions.each do |tool, (arguments, options)|
      output = StringIO.new
      CommandLine.new(output:).run([ tool.dasherize, *options ])

      assert_equal JSON.parse(output.string), call_tool(tool, **arguments), tool
    end
  end

  test "mistakes are explained in the tools' own words, never the command line's" do
    {
      [ "entries", { book: "Studio", unmatched: true } ] => "unmatched needs account",
      [ "income_statement", { book: "Studio", from: "2024-12-31", to: "2024-01-01" } ] => "from is after to",
      [ "accounts", { book: "Studio", as_of: "2024-02-30" } ] => "as_of must be a real date",
      [ "balance_sheet", { book: "Studio", as_of: "24-02-29" } ] => "YYYY-MM-DD",
      [ "accounts", { book: "Studo" } ] => "No book matches",
      [ "entries", { book: "Studio", search: "zebra\u0000x" } ] => "search can't contain a null character"
    }.each do |(tool, arguments), message|
      refused = call_tool(tool, error: true, **arguments)

      assert_match message, refused["error"]
      assert_no_match(/--|holocron/, refused.to_json)
    end
    assert_equal [ "Rental", "Studio" ], call_tool("accounts", error: true, book: "Studo")["books"]
    assert_no_match(/--[a-z]|bin\/holocron/, McpTools::TOOLS.values.flatten.map(&:to_h).to_json + McpTools::INSTRUCTIONS)
  end

  test "an entry is posted and corrected for the signed-in user, who the assistant can't choose" do
    entry = { book: "Studio", date: "2024-05-01", description: "Parking", notes: "Paid in cash, as the owner said",
      postings: [ { account: "Hosting", debit: "12.50" }, { account: "Checking", credit: "12.50" } ] }
    posted = call_tool("post", **entry)["posted"]
    call "post", error: true, **entry, date: "2024-05-02", recorded_by: users(:bookkeeper).email_address

    hosting, checking = posted["postings"].map(&:symbolize_keys)
    edited = call_tool("edit", book: "Studio", id: posted["id"], version: posted["version"], notes: "It was 13.00",
      postings: [ { **hosting, debit: "13.00" }, { **checking, credit: "13.00" } ])["edited"]

    assert_equal [ posted["id"], 1, "13.00" ], [ edited["id"], edited["version"], edited["postings"].first["debit"] ]
    assert_equal [ users(:owner) ] * 2, JournalEntry.find(posted["id"]).then { [ it.recorded_by, it.edited_by ] }
    assert_equal [ edited ], call_tool("entries", book: "Studio", id: posted["id"])["entries"]
  end

  test "an argument too large for the database is refused, not passed to it" do
    [ { offset: 10**30 }, { search: "z" * 60_000 } ].each do |arguments|
      call "entries", error: true, book: "Studio", **arguments
    end
  end

  private
    def call_tool(...) = JSON.parse(call(...))

    def call(name, error: false, **arguments)
      server = MCP::Server.new(tools: McpTools::TOOLS.values.flatten, server_context: { answers: Answers.new(Book.all), user: users(:owner) })
      answer = server.handle({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } })

      assert_equal error, answer.dig(:result, :isError), answer.to_json
      answer.dig(:result, :content).sole[:text]
    end
end
