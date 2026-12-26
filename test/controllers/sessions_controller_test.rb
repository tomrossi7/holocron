require "test_helper"

class SessionsControllerTest < ActionDispatch::IntegrationTest
  test "signing in shows the address to give an assistant" do
    get root_url
    assert_redirected_to new_session_url

    post session_url, params: { email_address: users(:owner).email_address, password: "correct horse battery" }
    follow_redirect!

    assert_includes response.body, McpController::URL
  end

  test "a wrong password signs nobody in" do
    post session_url, params: { email_address: users(:owner).email_address, password: "wrong horse battery" }

    assert_redirected_to new_session_url
    assert_nil cookies[:session_id]
  end

  test "signing out ends the session" do
    sign_in_as users(:owner)

    assert_difference -> { users(:owner).sessions.count }, -1 do
      delete session_url
    end
    get root_url
    assert_redirected_to new_session_url
  end

  test "a request that names another address is refused" do
    host! "elsewhere.example"

    get new_session_url
    assert_response :forbidden
  end
end
