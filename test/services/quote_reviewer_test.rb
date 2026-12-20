require_relative "../support/quote_fixtures"

class QuoteReviewerTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "contract on inclusive dates then additional discount and exact freshness limits" do
    result = ingest.result
    assert_equal 162, result["net_total"]
    assert_equal 19, result["effective_discount_pct"]
    assert_empty result["specialist_review_flags"]
  end

  test "a future contract uses list without an expiration warning" do
    change_report("contract_prices", "2026-10-12,2026-10-12", "2026-11-01,2026-12-31")
    result = reviewer_at(@now).review(@draft)
    assert_equal 180, result[:net_total]
    assert_empty result[:specialist_review_flags]
  end

  test "no contract uses list" do
    @draft["lines"].first["part_number"] = "B"
    result = @reviewer.review(@draft)
    assert_equal 18, result[:net_total]
    assert_equal 10, result[:effective_discount_pct]
    assert_empty result[:specialist_review_flags]
  end

  test "expiration flags only the affected line and falls back to list" do
    change_report("contract_prices", "2026-10-12,2026-10-12", "2026-01-01,2026-10-11")
    result = reviewer_at(@now).review(@draft)
    assert_equal 180, result[:net_total]
    assert_equal [{ line: 1, reason: "Expired contract, using list price" }], result[:specialist_review_flags]
  end

  test "confidence below the threshold is flagged" do
    @draft["lines"].first["extraction_confidence"] = 0.84
    assert_equal [{ line: 1, reason: "Extraction confidence 0.84" }], @reviewer.review(@draft)[:specialist_review_flags]
  end

  test "a 36 hour export is fresh until the next second" do
    @stock[:as_of] = @now.iso8601
    result = reviewer_at(@now + 1.second).review(@draft)
    assert_equal [{ line: nil, reason: QuoteReviewer::STALE_REPORT }], result[:specialist_review_flags]
  end

  test "missing metadata requires confirmation without losing prices" do
    @report.join("export_metadata.json").delete
    result = reviewer_at(@now).review(@draft)
    assert_equal 162, result[:net_total]
    assert_equal QuoteReviewer::STALE_REPORT, result[:specialist_review_flags].sole[:reason]
  end

  test "missing or corrupt pricing never produces a partial total" do
    @draft["lines"] << @draft["lines"].first.merge("line" => 2, "part_number" => "B")
    change_report("products", "B,10.00", "B,NaN")
    result = reviewer_at(@now).review(@draft)
    assert_nil result[:net_total]
    assert_nil result[:effective_discount_pct]
    assert_equal [{ line: 2, reason: "Pricing unavailable" }], result[:specialist_review_flags]
    @report.join("contract_prices.csv").delete
    assert_nil reviewer_at(@now).review(@draft)[:net_total]
  end

  test "bad contract amount or date cannot silently fall back to list" do
    change_report("contract_prices", "A,90,", "A,invalid,")
    assert_nil reviewer_at(@now).review(@draft)[:net_total]
    change_report("contract_prices", "A,invalid,2026-10-12", "A,90,bad-date")
    assert_nil reviewer_at(@now).review(@draft)[:net_total]
  end
end
