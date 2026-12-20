require "test_helper"

class HealthTest < ActionDispatch::IntegrationTest
  test "the application boots" do
    get "/up"
    assert_response :ok
  end
end
