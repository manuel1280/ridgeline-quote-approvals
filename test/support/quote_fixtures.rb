require "test_helper"
require "active_support/testing/constant_stubbing"

module QuoteFixtures
  extend ActiveSupport::Concern
  include ActiveSupport::Testing::ConstantStubbing
  Response = Struct.new(:code, :body)

  included do
    setup :prepare_quote
    teardown { FileUtils.remove_entry(@report) }
  end

  def prepare_quote
    @now = Time.iso8601("2026-10-12T09:30:00-05:00")
    @report = Pathname(Dir.mktmpdir)
    @report.join("approvers.csv").write(<<~CSV)
      approver_id,role,region,backup_approver_id,out_of_office_from,out_of_office_to
      S,quote_specialist,ALL,,,
      E,regional_manager,East,B,,
      M,regional_manager,West,B,2026-10-13,2026-10-14
      B,sales_operations_director,ALL,,,
      V,vp_sales,ALL,,,
    CSV
    @report.join("customers.csv").write("customer_id,region\nC,West\nEastCustomer,East\n")
    @report.join("products.csv").write("part_number,list_price\nA,100.00\nB,10.00\n")
    @report.join("contract_prices.csv").write("customer_id,part_number,contract_price,valid_from,valid_to\nC,A,90,2026-10-12,2026-10-12\n")
    @report.join("export_metadata.json").write({ exported_at: (@now - 36.hours).iso8601 }.to_json)
    @router = QuoteRouter.new(now: @now, report: @report)
    @draft = { "draft_id" => "D", "rfq_id" => "R", "customer_id" => "C", "created_at" => @now.iso8601,
      "proposed_discount_pct" => 10, "lines" => [
        { "line" => 1, "part_number" => "A", "quantity" => 2, "unit" => "EA", "extraction_confidence" => 0.85 }
      ] }
    @stock = { part_number: "A", warehouses: { W: 1 }, as_of: (@now - 24.hours).iso8601 }
    @delays = []
    @responses = []
    @calls = []
    @reviewer = reviewer_at(@now)
  end

  def reviewer_at(now)
    reviewer = QuoteReviewer.new(now: now, report: @report)
    delays = @delays
    calls, responses, stock = @calls, @responses, @stock
    reviewer.define_singleton_method(:request) do |part|
      calls << part
      response = responses.shift
      raise response if response.is_a?(Exception)
      response || Response.new("200", stock.merge(part_number: part).to_json)
    end
    reviewer.define_singleton_method(:sleep) { |delay| delays << delay }
    reviewer
  end

  def ingest(draft = @draft)
    Quote.ingest(draft, reviewer: @reviewer, router: @router, now: @now)
  end

  def change_report(file, old, new_value)
    path = @report.join("#{file}.csv")
    data = path.read
    assert_includes data, old
    path.write(data.sub(old, new_value))
  end

  def decide(quote, id = "S", decision = "approve", **options)
    quote.decide!(id, @router.role(id), decision, **options)
  end
end
