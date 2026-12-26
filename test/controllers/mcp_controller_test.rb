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

  test "what an assistant asks is kept out of the logs" do
    log = logged { mcp token, "tools/call", name: "entries", arguments: { book: "Studio", search: "zebra" } }

    assert_equal false, response.parsed_body.dig("result", "isError")
    assert_match "McpController#handle", log
    assert_no_match(/zebra|Studio/i, log)
  end

  test "a tool that breaks is reported, without what was asked reaching the assistant or the logs" do
    broken = Object.new
    broken.define_singleton_method(:entries) { |search:, **| raise ActiveRecord::StatementInvalid, "database is locked: SELECT 1 WHERE description LIKE '%#{search}%'" }

    log = logged do
      assert_error_reported(ActiveRecord::StatementInvalid) do
        with_new(Answers, broken) { mcp token, "tools/call", name: "entries", arguments: { book: "Studio", search: "zebra" } }
      end
    end

    assert_match "ActiveRecord::StatementInvalid", log
    assert_no_match(/zebra|locked/, log + response.body)
  end

  test "a connection that asks too often is turned away" do
    Rails.cache.define_singleton_method(:increment) { |*, **| 61 }

    mcp token, "tools/list"
    assert_response :too_many_requests
  ensure
    Rails.cache.singleton_class.remove_method(:increment)
  end

  private
    def token(resource: McpController::URL)
      application = Doorkeeper::Application.create!(name: "Assistant", redirect_uri: "https://assistant.example/callback", confidential: false)
      Doorkeeper::AccessToken.create!(application:, resource_owner_id: users(:owner).id, scopes: "read", resource:).plaintext_token
    end
end
