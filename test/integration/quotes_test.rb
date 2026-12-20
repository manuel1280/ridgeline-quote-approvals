require_relative "../support/quote_fixtures"

class QuotesApiTest < ActionDispatch::IntegrationTest
  include QuoteFixtures

  test "specialists list all quotes and managers see only their own" do
    ingest
    ingest(@draft.merge("draft_id" => "F", "rfq_id" => "other", "proposed_discount_pct" => 0))
    stub_const(QuoteReviewer, :REPORT, @report) do
      get "/quotes"
      assert_response :forbidden
      { "S" => %w[D F], "M" => ["D"], "E" => [] }.each do |id, drafts|
        get "/quotes", headers: { "X-User-Id" => id }
        assert_response :ok
        assert_equal drafts, response.parsed_body.pluck("draft_id")
      end
    end
  end

  test "editing remains a stub" do
    q = ingest
    stub_const(QuoteReviewer, :REPORT, @report) do
      patch "/quotes/D", headers: { "X-User-Id" => "S" }
      assert_response :not_implemented
      assert_equal @draft, q.reload.draft
    end
  end

  test "only the routed approver may reject after the initial specialist review" do
    q = ingest
    request_decision(nil)
    assert_response :forbidden
    assert_equal "unknown", q.reload.audit.last["actor"]
    request_decision("S")
    assert_response :ok
    request_decision("V", "reject")
    assert_response :forbidden
    assert_equal "forbidden", q.reload.audit.last["outcome"]
    request_decision("M", "reject")
    assert_response :ok
    assert_equal "rejected", q.reload.status
    assert_equal "approver_review", q.audit.last["before"]
    assert_equal "reject", q.audit.last["action"]
  end

  test "stale reporting must be confirmed by the specialist" do
    @reviewer = reviewer_at(@now + 1.minute)
    q = ingest
    request_decision("S", confirm_data: false)
    assert_response :conflict
    request_decision("S", confirm_data: true)
    assert_response :ok
    assert_equal true, q.reload.audit.last["confirm_data"]
  end

  test "every missing or out of stock line needs an explicit backorder" do
    @draft["lines"] << @draft["lines"].first.merge("part_number" => "B", "line" => 2)
    @responses << Response.new("404")
    @stock[:warehouses][:W] = 0
    q = ingest
    request_decision("S", confirm_data: true)
    assert_response :conflict
    request_decision("S", stock_resolutions: { "1" => "backorder" })
    assert_response :conflict
    resolutions = { "1" => "backorder", "2" => "backorder" }
    request_decision("S", stock_resolutions: resolutions)
    assert_response :ok
    assert_equal resolutions, q.reload.audit.last["stock_resolutions"]
  end

  test "substitution and removal require rejection and a newly priced draft" do
    @stock[:warehouses][:W] = 0
    q = ingest
    %w[substitute remove].each do |resolution|
      request_decision("S", stock_resolutions: { "1" => resolution })
      assert_response :conflict
    end
    request_decision("S", "reject", stock_resolutions: { "1" => "substitute" })
    assert_response :ok
    assert_equal "rejected", q.reload.status
    assert_equal "substitute", q.audit.last["stock_resolutions"]["1"]
  end

  test "only the assigned backup can act while the manager is absent" do
    change_report("approvers", "2026-10-13", "2026-10-12")
    @router = QuoteRouter.new(now: @now, report: @report)
    q = ingest
    assert_equal "B", q.result["approver_id"]
    request_decision("S")
    assert_response :ok
    request_decision("M")
    assert_response :forbidden
    request_decision("B")
    assert_response :ok
    assert_equal "final_signoff", q.reload.status
    request_decision("S")
    assert_response :ok
    assert_equal "approved", q.reload.status
  end

  test "a manager cannot approve a VP escalation" do
    @draft["proposed_discount_pct"] = 30
    q = ingest
    request_decision("S")
    assert_response :ok
    request_decision("M")
    assert_response :forbidden
    request_decision("V")
    assert_response :ok
    assert_equal "final_signoff", q.reload.status
  end

  private

  def request_decision(id, action = "approve", **params)
    stub_const(QuoteReviewer, :REPORT, @report) do
      post "/quotes/D/#{action}", headers: { "X-User-Id" => id }, params: params, as: :json
    end
  end
end
