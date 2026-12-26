# OAuth for the MCP server at /mcp. Options not named here keep Doorkeeper's defaults.
Doorkeeper.configure do
  # ApplicationController sends anyone who isn't signed in to the sign-in page, and back afterwards.
  base_controller "ApplicationController"
  resource_owner_authenticator { Current.user }

  # Assistants are public clients: an authorization code with PKCE, then refresh tokens to stay connected.
  grant_flows %w[ authorization_code ]
  force_pkce
  pkce_code_challenge_methods %w[ S256 ]
  use_refresh_token

  hash_token_secrets
  hash_application_secrets
  access_token_methods :from_bearer_authorization
  allow_token_introspection false

  default_scopes :read

  # An assistant names itself with the https URL of a document it publishes, as Claude and ChatGPT do, so a
  # person connects with only the MCP address (draft-ietf-oauth-client-id-metadata-document). Any assistant
  # may, with read access at most. The reply to such a client has to carry the issuer (RFC 9207).
  use_client_id_metadata_documents scopes: %w[ read ]
  issuer Rails.configuration.x.url

  # An assistant that runs on its user's own computer, as Claude Code and Cursor do, is sent back to
  # http://localhost on a port it picks (RFC 8252). That address never leaves the computer.
  allow_http_loopback_redirect_uris true

  # Every token is issued for the MCP server and nothing else (RFC 8707).
  resource_indicator_validator ->(resources, _client) { resources == [ McpController::URL ] }
  require_resource_indicator true
end
