require "csv"

class QuoteRouter
  RULES = QuoteReviewer::RULES

  def initialize(now: QuoteReviewer.now, report: QuoteReviewer::REPORT)
    @today = now.to_date
    @users = directory(report, "approvers", "approver_id")
    @customers = directory(report, "customers", "customer_id")
  end

  def role(id)
    @users[id]&.[]("role")
  end

  def route(customer, review)
    discount, net = review.values_at(:effective_discount_pct, :net_total)
    return blocked("Cannot route without pricing") unless net && discount

    region = @customers[customer]&.[]("region")
    return blocked("Customer region unavailable") if region.blank?
    return blocked("Approver directory unavailable") if @users.empty?

    if discount > RULES.fetch("manager_discount_max")
      user = @users.values.find { |row| row["role"] == "vp_sales" }
    elsif discount > RULES.fetch("specialist_discount_max") || net >= RULES.fetch("manager_net_min")
      user = @users.values.find { |row| row["role"] == "regional_manager" && row["region"] == region }
    else
      return { status: "specialist_only", approver_id: nil }
    end

    available_approver(user)
  end

  private

  def directory(report, name, key)
    CSV.read(report.join("#{name}.csv"), headers: true)
      .select { |row| row[key].present? }.index_by { |row| row[key] }
  rescue SystemCallError, CSV::MalformedCSVError
    {}
  end

  def available_approver(user)
    visited = Set.new
    while user
      id = user["approver_id"]
      return blocked("Circular backup chain") unless visited.add?(id)
      return blocked("Invalid approver role") if user["role"].blank? || user["role"] == "quote_specialist"

      first, last = user.values_at("out_of_office_from", "out_of_office_to")
      if first.present? || last.present?
        from = Date.iso8601(first.to_s)
        to = Date.iso8601(last.to_s)
        return blocked("Invalid absence dates") if to < from
        if @today.between?(from, to)
          user = @users[user["backup_approver_id"]]
          next
        end
      end
      return { status: "approver_required", approver_id: id }
    end
    blocked("Required approver or backup unavailable")
  rescue Date::Error
    blocked("Invalid absence dates")
  end

  def blocked(reason)
    { status: "approver_required", approver_id: nil, routing_error: reason }
  end
end
