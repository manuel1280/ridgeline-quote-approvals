require_relative "../support/quote_fixtures"
require "rake"
require "socket"

class QuotesTaskTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "the batch isolates failures, preserves input order and exports only the required fields" do
    duplicate = @draft.merge("draft_id" => "copy", "created_at" => (@now + 1.hour).iso8601)
    missing = @draft.merge("draft_id" => "missing", "rfq_id" => "R2", "customer_id" => "unknown")
    broken = @draft.deep_dup.merge("draft_id" => "broken", "rfq_id" => "R3")
    broken["lines"].first["part_number"] = "B"
    change_report("products", "B,10.00", "B,bad")
    drafts = [duplicate, missing, broken, @draft]
    input = @report.join("input.json")
    input.write({ drafts: drafts }.to_json)

    with_stock_api do |url|
      results = run_batch(input, url)
      assert_equal drafts.pluck("draft_id"), results.pluck("draft_id")
      results.each do |row|
        assert_equal %w[approver_id draft_id duplicate_of effective_discount_pct net_total specialist_review_flags status], row.keys.sort
      end
      copy, no_customer, no_price, valid = results
      assert_equal "duplicate", copy["status"]
      assert_equal "D", copy["duplicate_of"]
      assert_nil copy["net_total"]
      assert_nil no_price["net_total"]
      assert_includes no_price["specialist_review_flags"].pluck("reason"), "Pricing unavailable"
      assert_equal "approver_required", no_customer["status"]
      assert_nil no_customer["approver_id"]
      assert_match /region/, no_customer["specialist_review_flags"].sole["reason"]
      assert_equal "M", valid["approver_id"]
      assert_equal 19, valid["effective_discount_pct"]
      assert_equal 162, valid["net_total"]
      assert_empty valid["specialist_review_flags"]

      later = run_batch(input, url, @now + 1.hour)
      assert_includes later.last["specialist_review_flags"].pluck("reason"), QuoteReviewer::STALE_REPORT
      assert_equal drafts.size, Quote.count
    end
  end

  private

  def run_batch(input, url, now = @now)
    output = @report.join("output/results.json")
    settings = { "OUTPUT_PATH" => output.to_s, "STOCK_API_URL" => url, "QUOTE_NOW" => now.iso8601 }
    previous = ENV.slice(*settings.keys)
    ENV.update(settings)
    Rails.application.load_tasks unless Rake::Task.task_defined?("quotes:process")
    stub_const(QuoteReviewer, :REPORT, @report) do
      task = Rake::Task["quotes:process"]
      task.reenable
      capture_io { task.invoke(input.to_s) }
    end
    JSON.parse(output.read)
  ensure
    settings.each_key { |key| ENV[key] = previous[key] }
  end

  def with_stock_api
    server = TCPServer.new("127.0.0.1", 0)
    worker = Thread.new do
      loop do
        client = server.accept
        begin
          part = client.gets.split[1].split("/").last
          while (line = client.gets) && line != "\r\n"
            # Consume HTTP request headers.
          end
          body = @stock.merge(part_number: part).to_json
          client.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        ensure
          client.close
        end
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}"
  ensure
    worker&.kill&.join
    server&.close
  end
end
