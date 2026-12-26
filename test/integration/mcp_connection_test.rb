require "test_helper"
require "open3"

class McpConnectionTest < ActionDispatch::IntegrationTest
  # The documents the assistants publish, as fetched on 2026-12-26.
  CLAUDE = { client_id: "https://claude.ai/oauth/mcp-oauth-client-metadata", client_name: "Claude", client_uri: "https://claude.ai",
    redirect_uris: [ "https://claude.ai/api/mcp/auth_callback" ],
    grant_types: [ "authorization_code", "refresh_token", "urn:ietf:params:oauth:grant-type:jwt-bearer" ], response_types: [ "code" ],
    token_endpoint_auth_method: "none" }
  CHATGPT = { client_id: "https://chatgpt.com/oauth/client.json", client_uri: "https://chatgpt.com/",
    client_ip_ranges_uri: "https://openai.com/chatgpt-connectors-oauth.json", redirect_uris: [ "https://chatgpt.com/connector_platform_oauth_redirect" ],
    client_name: "ChatGPT", logo_uri: "https://persistent.oaistatic.com/sonic/misc/openai-logo.png",
    token_endpoint_auth_method: "private_key_jwt", token_endpoint_auth_methods_supported: [ "none", "private_key_jwt" ],
    grant_types: [ "authorization_code", "refresh_token", "urn:ietf:params:oauth:grant-type:jwt-bearer" ], response_types: [ "code" ],
    token_endpoint_auth_signing_alg: "RS256", jwks_uri: "https://chatgpt.com/oauth/jwks.json" }

  CLAUDE_CODE = { client_id: "https://claude.ai/oauth/claude-code-client-metadata", client_name: "Claude Code", client_uri: "https://claude.ai",
    redirect_uris: [ "http://localhost/callback", "http://127.0.0.1/callback" ], grant_types: [ "authorization_code", "refresh_token" ],
    response_types: [ "code" ], application_type: "native", token_endpoint_auth_method: "none" }

  # Claude Code runs on its user's own computer and listens there on a port it picks when it connects.
  { "Claude" => [ CLAUDE, "https://claude.ai/api/mcp/auth_callback" ], "ChatGPT" => [ CHATGPT, "https://chatgpt.com/connector_platform_oauth_redirect" ],
    "Claude Code" => [ CLAUDE_CODE, "http://localhost:51827/callback" ] }.each do |assistant, (document, redirect_uri)|
    test "#{assistant} connects with only the MCP address, reads the books once its user signs in, and stays connected" do
      client_id = document[:client_id]
      verifier = SecureRandom.urlsafe_base64(48)

      post McpController::URL, params: { jsonrpc: "2.0", id: 1, method: "tools/list" }, as: :json
      assert_response :unauthorized
      get response.headers["WWW-Authenticate"][/resource_metadata="(.+)"/, 1]
      resource, issuer = response.parsed_body["resource"], response.parsed_body["authorization_servers"].sole
      assert_equal McpController::URL, resource

      get "#{issuer}/.well-known/oauth-authorization-server"
      server = response.parsed_body
      assert_equal [ issuer, true, [ "S256" ] ], server.values_at("issuer", "client_id_metadata_document_supported", "code_challenge_methods_supported")
      assert_includes server["token_endpoint_auth_methods_supported"], "none"

      secrets = [ verifier ]
      log = logged do
        published document do
          get server["authorization_endpoint"], params: { client_id:, redirect_uri:, response_type: "code", state: "kept", resource:,
            code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), code_challenge_method: "S256" }
          assert_redirected_to new_session_url

          post session_url, params: { email_address: users(:owner).email_address, password: "correct horse battery" }
          follow_redirect!
          assert_includes response.body, "#{URI(client_id).host}: #{document[:client_name]}"

          submit_consent "Authorize"
          callback = Rack::Utils.parse_query(URI(response.location).query)
          assert_equal [ redirect_uri, issuer, "kept" ], [ response.location.split("?").first, *callback.values_at("iss", "state") ]

          post server["token_endpoint"], params: { grant_type: "authorization_code", code: callback.fetch("code"), redirect_uri:, client_id:, code_verifier: verifier, resource: }
          token, refresh_token = response.parsed_body.fetch_values("access_token", "refresh_token")
          assert_not Doorkeeper::AccessToken.exists?(token:) || Doorkeeper::AccessToken.exists?(refresh_token:)
          secrets.push callback.fetch("code"), token, refresh_token

          mcp token, "initialize", protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: assistant, version: "1" }
          assert_equal "holocron", response.parsed_body.dig("result", "serverInfo", "name")

          mcp token, "tools/call", name: "books"
          assert_equal [ "Rental", "Studio" ], JSON.parse(response.parsed_body.dig("result", "content").sole["text"])["books"].pluck("name")

          post server["token_endpoint"], params: { grant_type: "refresh_token", refresh_token:, client_id: }
          mcp response.parsed_body.fetch("access_token"), "tools/list"
          assert_equal McpTools::ALL.map(&:tool_name), response.parsed_body.dig("result", "tools").pluck("name")
        end
      end
      assert_empty secrets.select { log.include?(it) }, "Secrets in the log"
    end
  end

  test "an assistant is refused unless it asks for the MCP address and can prove the request was its own" do
    application = Doorkeeper::Application.create!(name: "Assistant", redirect_uri: "https://assistant.example/callback", confidential: false)
    request = { client_id: application.uid, redirect_uri: application.redirect_uri, response_type: "code", resource: McpController::URL,
      code_challenge: SecureRandom.urlsafe_base64(32), code_challenge_method: "S256" }
    sign_in_as users(:owner)

    { request.except(:resource) => "invalid_target", request.merge(resource: "https://elsewhere.example/mcp") => "invalid_target",
      request.except(:code_challenge, :code_challenge_method) => "invalid_request.invalid_code_challenge",
      request.merge(code_challenge_method: "plain") => "invalid_code_challenge_method.one" }.each do |refused, error|
      get oauth_authorization_url, params: refused

      assert_includes CGI.unescapeHTML(response.body), I18n.t(error, scope: "doorkeeper.errors.messages", challenge_methods: "S256")
      assert_select "form", false
    end

    get oauth_authorization_url, params: request
    assert_select "form"
  end

  test "an address configured with a trailing slash is the same address" do
    environment = { "HOLOCRON_URL" => "https://books.example/", "RAILS_ENV" => "production", "SECRET_KEY_BASE" => "x" * 64,
      "RAILS_LOG_LEVEL" => "fatal", "DATABASE_URL" => "sqlite3:#{Book.connection_db_config.database}" }
    output, status = Open3.capture2e(environment, Rails.root.join("bin/rails").to_s, "runner", "puts McpController::URL, Doorkeeper.config.issuer")

    assert status.success?, output
    assert_equal [ "https://books.example/mcp", "https://books.example" ], output.lines(chomp: true).last(2)
  end

  test "an assistant new to this server reaches the approval page when two of its requests arrive at once" do
    sign_in_as users(:owner)
    Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear

    # The other request stores the assistant while this one is fetching its document. It's written past
    # Active Record, as another connection's write would be, so this request's cached lookups aren't cleared.
    site = Object.new
    site.define_singleton_method(:fetch) do |_url|
      Doorkeeper::Application.lease_connection.raw_connection.execute(
        "INSERT INTO oauth_applications (name, uid, secret, redirect_uri, scopes, confidential, client_id_metadata_materialized_at, created_at, updated_at) " \
        "VALUES ('claude.ai: Claude', ?, '', ?, 'read', 0, datetime('now'), datetime('now'), datetime('now'))", [ CLAUDE[:client_id], CLAUDE[:redirect_uris].sole ])
      CLAUDE.to_json
    end

    with_new Doorkeeper::HttpFetcher, site do
      get oauth_authorization_url, params: { client_id: CLAUDE[:client_id], redirect_uri: CLAUDE[:redirect_uris].sole, response_type: "code",
        resource: McpController::URL, code_challenge: SecureRandom.urlsafe_base64(32), code_challenge_method: "S256" }
    end

    assert_select "form"
  end

  test "an address that asks to connect too often is turned away" do
    sign_in_as users(:owner)
    Rails.cache.define_singleton_method(:increment) { |*, **| 11 }

    get oauth_authorization_url
    assert_response :too_many_requests
  ensure
    Rails.cache.singleton_class.remove_method(:increment)
  end

  private
    # Stands in for the fetch of an assistant's document, which Doorkeeper keeps for a minute.
    def published(document, &)
      Doorkeeper::OAuth::ClientIdMetadataDocument.cache.clear
      site = Object.new
      site.define_singleton_method(:fetch) { |url| url == document[:client_id] ? document.to_json : raise(Doorkeeper::HttpFetcher::FetchError, "Nothing is published at #{url}") }

      with_new(Doorkeeper::HttpFetcher, site, &)
    end

    def submit_consent(button)
      form = css_select("form").find { it.at_css("input[type=submit][value='#{button}']") }
      post form["action"], params: URI.encode_www_form(form.css("input[name]").map { [ it["name"], it["value"] ] })
    end
end
