require_relative "../support/quote_fixtures"

class StockTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "503 and timeout recover" do
    @responses.push(Response.new("503"), Net::ReadTimeout.new)
    assert_empty ingest.result["specialist_review_flags"]
    assert_equal 3, @calls.size
  end

  test "exhausted stock failures preserve routing" do
    @responses.push(Errno::ECONNREFUSED.new, Response.new("200", "{"), Response.new("503"))
    result = ingest.result
    assert_equal "M", result["approver_id"]
    assert_match /unavailable/, result["specialist_review_flags"].first["reason"]
    assert_equal 3, @calls.size
  end

  test "404 is flagged without retry" do
    @responses << Response.new("404")
    assert_match /not found/, ingest.result["specialist_review_flags"].first["reason"]
    assert_equal 1, @calls.size
  end

  test "stock older than 24 hours is stale" do
    @stock[:as_of] = (@now - 24.hours - 1.second).iso8601
    assert_equal [{ line: 1, reason: "Stock stale or undated" }], @reviewer.review(@draft)[:specialist_review_flags]
  end

  test "stock in one warehouse is enough, all zero triggers review" do
    @stock[:warehouses] = { W: 0, E: 2 }
    assert_empty @reviewer.review(@draft)[:specialist_review_flags]
    @stock[:warehouses][:E] = 0
    assert_equal [{ line: 1, reason: "Out of stock" }], @reviewer.review(@draft)[:specialist_review_flags]
  end

  test "wrong part, missing warehouses and invalid stock values retry with backoff" do
    @responses.push(Response.new("200", @stock.merge(part_number: "B").to_json),
      Response.new("200", @stock.except(:warehouses).to_json),
      Response.new("200", @stock.merge(warehouses: { W: "unknown" }).to_json))
    result = @reviewer.review(@draft)
    assert_equal [0.1, 0.2], @delays
    assert_equal "Stock unavailable after retries", result[:specialist_review_flags].sole[:reason]
  end
end
