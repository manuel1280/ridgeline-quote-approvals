class Quote < ApplicationRecord
  def self.ingest(draft, reviewer:, router:, now:)
    quote = find_or_initialize_by(draft_id: draft.fetch("draft_id"))
    quote.process!(draft, reviewer, router, now)
    quote
  end

  def process!(input, reviewer, router, now)
    if persisted?
      raise "Changed draft requires editing: #{draft_id}" unless draft == input
      return unless status == "specialist_review"
    else
      assign_attributes(draft: input, rfq_id: input.fetch("rfq_id"),
        received_at: Time.iso8601(input.fetch("created_at")))
      original = find_original
      return mark_duplicate(original, now) if original
    end

    # Network requests must finish before we lock and recheck the workflow.
    review = reviewer.review(input)
    route = router.route(input.fetch("customer_id"), review)
    if (error = route.delete(:routing_error))
      review[:specialist_review_flags] << { line: nil, reason: error }
    end

    # Round only after routing, so a fractional discount cannot bypass a tier.
    review[:net_total] = review[:net_total]&.round(2)&.to_f
    review[:effective_discount_pct] = review[:effective_discount_pct]&.round(2)&.to_f
    reviewed = review.merge(route, draft_id: draft_id, duplicate_of: nil).as_json
    with_lock { save_review(reviewed, now) }
  end

  def signature
    draft.fetch("lines").map { |line| line.values_at("part_number", "quantity", "unit") }.sort
  end

  def find_original
    window = QuoteReviewer::RULES.fetch("duplicate_hours").hours
    match = Quote.where(rfq_id: rfq_id, received_at: (received_at - window)..received_at)
      .order(:received_at, :id).find { |other| other.signature == signature }
    match && (match.result["duplicate_of"] || match.draft_id)
  end

  def decide!(actor, role, decision, confirm_data: false, stock_resolutions: {})
    with_lock do
      outcome = decision_error(actor, role, decision, confirm_data, stock_resolutions)
      if outcome
        record!(actor, decision, status, outcome: outcome)
        next outcome
      end

      target = decision == "reject" ? "rejected" : next_stage
      record!(actor, decision, target, confirm_data: confirm_data, stock_resolutions: stock_resolutions)
      :ok
    end
  end

  private

  def mark_duplicate(original, now)
    self.result = { draft_id: draft_id, status: "duplicate", duplicate_of: original,
      net_total: nil, effective_discount_pct: nil, approver_id: nil, specialist_review_flags: [] }
    record!("system", "duplicate", "duplicate", evaluated_at: now.iso8601)
  end

  def save_review(reviewed, now)
    if new_record?
      self.result = reviewed
      record!("system", "route", "specialist_review", evaluated_at: now.iso8601)
    elsif status == "specialist_review" && result != reviewed
      previous = result
      self.result = reviewed
      record!("system", "refresh", status, evaluated_at: now.iso8601,
        previous_result: previous, new_result: reviewed)
    end
  end

  def decision_error(actor, role, decision, confirmed, resolutions)
    return :forbidden if role.blank?
    case status
    when "specialist_review", "final_signoff"
      return :forbidden unless role == "quote_specialist"
    when "approver_review"
      return :forbidden unless actor == result["approver_id"]
    else
      return :conflict
    end

    return :conflict unless %w[approve reject].include?(decision)
    if decision == "approve"
      return :conflict unless result["net_total"]
      return :conflict if result["status"] == "approver_required" && result["approver_id"].blank?
    end
    if status == "specialist_review"
      check_flags(decision, confirmed, resolutions)
    elsif resolutions.any?
      :conflict
    end
  end

  def check_flags(decision, confirmed, resolutions)
    flags = result.fetch("specialist_review_flags")
    stale = [QuoteReviewer::STALE_REPORT, QuoteReviewer::STALE_STOCK, QuoteReviewer::UNAVAILABLE]
    if decision == "approve" && flags.any? { |flag| stale.include?(flag["reason"]) }
      return :conflict unless confirmed == true
    end

    lines = flags.filter_map do |flag|
      flag["line"].to_s if [QuoteReviewer::OUT_OF_STOCK, QuoteReviewer::NOT_FOUND].include?(flag["reason"])
    end
    # Removing or substituting an item requires a new priced draft.
    if decision == "approve"
      return :conflict unless resolutions.keys.sort == lines.sort && resolutions.values.all?("backorder")
    elsif (resolutions.keys - lines).any? || (resolutions.values - %w[substitute remove]).any?
      return :conflict
    end
    nil
  end

  def next_stage
    return "approver_review" if status == "specialist_review" && result["approver_id"]
    return "final_signoff" if status == "approver_review"

    "approved"
  end

  def record!(actor, action, target, **details)
    audit << { actor: actor, action: action, at: Time.current.iso8601(6),
      before: status, after: target, **details }
    update!(status: target)
  end
end
