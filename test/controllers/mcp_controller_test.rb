require "test_helper"

class McpControllerTest < ActionDispatch::IntegrationTest
  test "a token works only if it was issued for this address" do
    [ nil, "https://elsewhere.example/mcp" ].each do |resource|
      mcp token(resource:), "tools/list"

      assert_response :unauthorized
      assert_includes response.headers["WWW-Authenticate"], McpController::METADATA_URL
    end
  end

  test "a revoked token stops working" do
    connection = token
    Doorkeeper::AccessToken.last.revoke

    mcp connection, "tools/list"
    assert_response :unauthorized
  end

  test "a token is only taken from the Authorization header, so it never sits in an address" do
    post mcp_url(access_token: token), params: { jsonrpc: "2.0", id: 1, method: "tools/list" }, as: :json

    assert_response :unauthorized
  end

  test "an assistant has only the tools its permissions give it" do
    { "read" => McpTools::TOOLS["read"], "write" => McpTools::TOOLS["write"], "read write" => McpTools::TOOLS.values.flatten }.each do |scopes, tools|
      mcp token(scopes:), "tools/list"

      assert_equal tools.map(&:tool_name), response.parsed_body.dig("result", "tools").pluck("name")
    end
    assert_equal [ false ], response.parsed_body.dig("result", "tools").last(McpTools::TOOLS["write"].size).map { it.dig("annotations", "readOnlyHint") }.uniq
  end

  test "an assistant records an entry only with permission to write, as the user who gave it" do
    entry = { book_id: books(:studio).id, date: "2024-05-01", description: "Parking",
      postings: [ { account_id: accounts(:hosting).id, debit: "12.50" }, { account_id: accounts(:checking).id, credit: "12.50" } ] }

    assert_no_difference -> { JournalEntry.count } do
      mcp token(scopes: "read"), "tools/call", name: "post", arguments: entry
    end

    mcp token(scopes: "read write"), "tools/call", name: "post", arguments: entry
    assert_equal false, response.parsed_body.dig("result", "isError")
    assert_equal users(:owner), JournalEntry.last.recorded_by
  end

  test "what an assistant asks is kept out of the logs" do
    log = logged { mcp token, "tools/call", name: "entries", arguments: { book_id: books(:studio).id, search: "zebra" } }

    assert_equal false, response.parsed_body.dig("result", "isError")
    assert_match "McpController#handle", log
    assert_no_match(/zebra|Studio/i, log)
  end

  test "a tool that breaks is reported, without what was asked reaching the assistant or the logs" do
    broken = Object.new
    broken.define_singleton_method(:entries) { |search:, **| raise ActiveRecord::StatementInvalid, "database is locked: SELECT 1 WHERE description LIKE '%#{search}%'" }

    log = logged do
      assert_error_reported(ActiveRecord::StatementInvalid) do
        with_new(Answers, broken) { mcp token, "tools/call", name: "entries", arguments: { book_id: books(:studio).id, search: "zebra" } }
      end
    end

    assert_match "ActiveRecord::StatementInvalid", log
    assert_no_match(/zebra|locked/, log + response.body)
  end

  private
    def token(resource: McpController::URL, scopes: "read")
      application = Doorkeeper::Application.create!(name: "Assistant", redirect_uri: "https://assistant.example/callback", confidential: false)
      Doorkeeper::AccessToken.create!(application:, resource_owner_id: users(:owner).id, scopes:, resource:).plaintext_token
    end
end
