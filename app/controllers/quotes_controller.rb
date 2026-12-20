class QuotesController < ApplicationController
  before_action :identify

  def index
    quotes = Quote.order(:id)
    unless @role == "quote_specialist"
      quotes = quotes.where("json_extract(result, '$.approver_id') = ?", @actor)
    end
    render json: quotes
  end

  def approve
    decide("approve")
  end

  def reject
    decide("reject")
  end

  def update
    head :not_implemented
  end

  private

  def identify
    @actor = request.headers["X-User-Id"]
    @role = QuoteRouter.new.role(@actor)
    return if @role.present?

    if %w[approve reject].include?(action_name)
      quote = Quote.find_by(draft_id: params[:id])
      quote&.decide!("unknown", nil, action_name)
    end
    head :forbidden
  end

  def decide(action)
    quote = Quote.find_by!(draft_id: params[:id])
    review = params.permit(:confirm_data, stock_resolutions: {})
    outcome = quote.decide!(@actor, @role, action,
      confirm_data: review[:confirm_data].to_s == "true",
      stock_resolutions: review[:stock_resolutions].to_h.stringify_keys)
    return head outcome unless outcome == :ok
    render json: quote
  end
end
