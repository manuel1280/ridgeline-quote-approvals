require_relative "../support/quote_fixtures"

class DuplicatesTest < ActiveSupport::TestCase
  include QuoteFixtures

  test "reordered lines match within window, changed quantities and older drafts do not" do
    @draft["lines"] << @draft["lines"].first.merge("line" => 2, "part_number" => "B")
    ingest
    copy = @draft.deep_dup.merge("draft_id" => "E")
    copy["lines"].reverse!
    duplicate = ingest(copy)
    assert_equal "D", duplicate.result["duplicate_of"]
    assert_equal "duplicate", duplicate.status
    assert_equal :conflict, duplicate.decide!("S", "quote_specialist", "approve")
    assert_equal 2, @calls.size
    copy["lines"].first["quantity"] += 1
    assert_equal "specialist_review", ingest(copy.merge("draft_id" => "F")).status
    assert_equal "specialist_review", ingest(@draft.merge("draft_id" => "G", "created_at" => (@now + 25.hours).iso8601)).status
  end

  test "the exact 24 hour boundary is inclusive" do
    ingest
    assert_equal "D", copy_at("E", 24.hours).result["duplicate_of"]
  end

  test "a duplicate of a duplicate references the first draft" do
    ingest
    copy_at("E", 20.hours)
    assert_equal "D", copy_at("F", 40.hours).result["duplicate_of"]
    assert_equal 1, @calls.size
  end

  test "different RFQs and units are independent drafts" do
    ingest
    assert_nil ingest(@draft.merge("draft_id" => "E", "rfq_id" => "other")).result["duplicate_of"]
    copy = @draft.deep_dup.merge("draft_id" => "F")
    copy["lines"].first["unit"] = "BOX"
    assert_nil ingest(copy).result["duplicate_of"]
  end

  private

  def copy_at(id, offset)
    ingest(@draft.merge("draft_id" => id, "created_at" => (@now + offset).iso8601))
  end
end
