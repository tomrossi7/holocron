require "test_helper"

class UserTest < ActiveSupport::TestCase
  test "a password has to be long, because the sign-in page is open to anyone" do
    assert_not User.new(email_address: "sam@example.com", password: "short horse").valid?
    assert User.new(email_address: "sam@example.com", password: "longer horse").valid?
  end

  test "removing a user ends their sessions and their assistants' connections" do
    application = Doorkeeper::Application.create!(name: "Assistant", redirect_uri: "https://assistant.example/callback", confidential: false)
    user = users(:owner)
    user.sessions.create!
    user.access_grants.create!(application:, redirect_uri: application.redirect_uri, expires_in: 600, scopes: "read",
      code_challenge: "challenge", code_challenge_method: "S256", resource: McpController::URL)
    user.access_tokens.create!(application:, scopes: "read", resource: McpController::URL)

    user.destroy!

    assert_equal [ 0, 0, 0 ], [ Session, Doorkeeper::AccessGrant, Doorkeeper::AccessToken ].map(&:count)
  end
end
