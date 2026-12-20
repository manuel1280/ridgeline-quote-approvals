require_relative "../support/quote_fixtures"

class QuoteRouterTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "tier boundaries and VP precedence" do
    [[15, 24999.99, nil], [15, 25000, "M"], [15.01, 100, "M"], [25, 100, "M"], [25.01, 30000, "V"]].each do |pct, total, id|
      route = @router.route("C", effective_discount_pct: pct, net_total: total)
      assert_equal [id], [route[:approver_id]]
      assert_equal(id ? "approver_required" : "specialist_only", route[:status])
    end
  end

  test "backup on both inclusive dates" do
    [1, 2].each do |days|
      router = QuoteRouter.new(now: @now + days.days, report: @report)
      assert_equal "B", router.route("C", effective_discount_pct: 16, net_total: 10)[:approver_id]
    end
  end

  test "the customer region selects the right manager" do
    route = @router.route("EastCustomer", effective_discount_pct: 16, net_total: 1)
    assert_equal "E", route[:approver_id]
  end

  test "a second absent approver delegates again" do
    change_report("approvers", "B,sales_operations_director,ALL,,,", "B,sales_operations_director,ALL,V,2026-10-12,2026-10-15")
    assert_equal "V", route_during_absence[:approver_id]
  end

  test "a cycle fails closed" do
    change_report("approvers", "B,sales_operations_director,ALL,,,", "B,sales_operations_director,ALL,M,2026-10-12,2026-10-15")
    assert_match /Circular/, route_during_absence[:routing_error]
  end

  test "a missing backup never falls back to specialist approval" do
    change_report("approvers", "West,B,", "West,missing,")
    result = route_during_absence
    assert_nil result[:approver_id]
    assert_equal "approver_required", result[:status]
    assert_match /unavailable/, result[:routing_error]
  end

  test "missing directories do not crash processing" do
    %w[approvers customers].each do |name|
      path = @report.join("#{name}.csv")
      data = path.read
      path.delete
      assert_match /unavailable/, route_during_absence[:routing_error]
      path.write(data)
    end
  end

  private

  def route_during_absence
    router = QuoteRouter.new(now: @now + 1.day, report: @report)
    router.route("C", effective_discount_pct: 16, net_total: 10)
  end
end
