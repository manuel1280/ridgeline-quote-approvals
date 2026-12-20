require_relative "../support/quote_fixtures"

class QuoteTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "missing price blocks approval without guessing" do
    @draft["lines"].first["part_number"] = "UNKNOWN"
    q = ingest
    assert_nil q.result["net_total"]
    assert_equal :conflict, q.decide!("S", "quote_specialist", "approve")
  end

  test "specialist alone completes a low discount quote and repeat ingestion preserves approval" do
    @draft["proposed_discount_pct"] = 0
    q = ingest
    assert_equal :ok, q.decide!("S", "quote_specialist", "approve")
    assert_equal "approved", ingest.status
    assert_equal 1, @calls.size
  end

  test "fractional discounts route before rounding for display" do
    @draft["lines"].first["part_number"] = "B"
    @draft["lines"].first["quantity"] = 100
    [[15.004, "M"], [25.004, "V"]].each do |pct, approver|
      q = ingest(@draft.merge("draft_id" => "D#{pct}", "rfq_id" => "R#{pct}", "proposed_discount_pct" => pct))
      assert_equal pct.round(2), q.result["effective_discount_pct"]
      assert_equal approver, q.result["approver_id"]
    end
  end

  test "routing failure holds the quote until data is restored" do
    @draft["customer_id"] = "absent"
    q = ingest
    assert_nil q.result["approver_id"]
    assert_match /region unavailable/, q.result["specialist_review_flags"].sole["reason"]
    assert_equal :conflict, decide(q, confirm_data: true)
    assert_equal "specialist_review", q.reload.status
    assert_equal :ok, decide(q, "S", "reject")
  end

  test "refresh updates pending checks and audits only changed results" do
    first = ingest
    assert_equal first.id, ingest.id
    assert_equal 1, first.reload.audit.size
    @stock[:warehouses][:W] = 0
    refreshed = ingest
    assert_equal first.id, refreshed.id
    event = refreshed.audit.last
    assert_equal "refresh", event["action"]
    assert_empty event["previous_result"]["specialist_review_flags"]
    assert_equal refreshed.result, event["new_result"]
    @stock[:warehouses][:W] = 2
    assert_empty ingest.result["specialist_review_flags"]
    assert_equal 1, Quote.count
  end

  test "a rerun preserves a specialist decision awaiting escalation" do
    q = ingest
    assert_equal :ok, decide(q)
    @stock[:warehouses][:W] = 0
    assert_equal "approver_review", ingest.status
    assert_equal 1, @calls.size
    assert_raises(RuntimeError) { ingest(@draft.merge("proposed_discount_pct" => 40)) }
  end

  test "the audit uses actual action times independently of the simulated reporting clock" do
    travel_to Time.utc(2027, 3, 1, 14, 0, 0) do
      q = ingest
      assert_equal @now.iso8601, q.audit.first["evaluated_at"]
      %w[S M S].each do |id|
        travel 1.minute
        assert_equal :ok, decide(q, id)
      end
      events = q.reload.audit
      assert_equal %w[route approve approve approve], events.pluck("action")
      assert_equal %w[system S M S], events.pluck("actor")
      assert_equal [nil, "specialist_review", "approver_review", "final_signoff"], events.pluck("before")
      assert_equal %w[specialist_review approver_review final_signoff approved], events.pluck("after")
      assert_equal (0..3).map { |m| Time.utc(2027, 3, 1, 14, m) }, events.map { |e| Time.iso8601(e["at"]) }
    end
  end

  test "forbidden and conflicting attempts cannot advance or reopen a quote" do
    q = ingest
    assert_equal :forbidden, decide(q, "M")
    assert_equal :ok, decide(q)
    assert_equal :forbidden, decide(q, "V")
    assert_equal :ok, decide(q, "M")
    assert_equal :forbidden, decide(q, "M")
    assert_equal :ok, decide(q)
    assert_equal :conflict, decide(q, "S", "reject")
    assert_equal "approved", q.reload.status
    failures = q.audit.select { |event| event["outcome"] }
    assert_equal %w[forbidden forbidden forbidden conflict], failures.pluck("outcome")
    assert_equal failures.pluck("before"), failures.pluck("after")
  end

  test "stale stock and exhausted retries require specialist confirmation" do
    @stock[:as_of] = (@now - 25.hours).iso8601
    assert_equal :conflict, decide(ingest)
    3.times { @responses << Response.new("503") }
    q = ingest
    assert_equal :conflict, decide(q)
    assert_equal :ok, decide(q, confirm_data: true)
    assert_equal :ok, decide(q, "M")
    assert_equal :ok, decide(q)
  end
end
