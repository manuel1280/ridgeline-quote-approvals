require "csv"
require "net/http"

class QuoteReviewer
  RULES = YAML.load_file(Rails.root.join("config/quote_rules.yml")).freeze
  REPORT = Rails.root.join("data/reporting_db")

  STALE_REPORT = "Reporting export stale or undated. Confirm prices."
  STALE_STOCK = "Stock stale or undated"
  UNAVAILABLE = "Stock unavailable after retries"
  NOT_FOUND = "Part not found in stock API"
  OUT_OF_STOCK = "Out of stock"

  def self.now
    Time.iso8601(ENV.fetch("QUOTE_NOW", "2026-10-12T09:30:00-05:00")).in_time_zone("Central Time (US & Canada)")
  end

  def initialize(now: self.class.now, report: REPORT, url: ENV.fetch("STOCK_API_URL", "http://localhost:8080"))
    @now, @url = now, url
    @products = rows(report, "products").index_by { |row| row[:part_number] }
    @contracts = rows(report, "contract_prices").group_by { |row| row.values_at(:customer_id, :part_number) }
    metadata = JSON.parse(report.join("export_metadata.json").read)
    @exported = metadata["exported_at"] if metadata.is_a?(Hash)
  rescue SystemCallError, JSON::ParserError
    @exported = nil
  end

  def review(draft)
    flags = []
    if stale?(@exported, "reporting_hours")
      flags << { line: nil, reason: STALE_REPORT }
    end
    list = base = 0
    lines = draft.fetch("lines").map do |line|
      number, part, qty, confidence = line.values_at("line", "part_number", "quantity", "extraction_confidence")
      if confidence < RULES["confidence_min"]
        flags << { line: number, reason: "Extraction confidence %.2f" % confidence }
      end
      stock_flags(part).each { |reason| flags << { line: number, reason: reason } }
      prices = prices_for(draft.fetch("customer_id"), part)
      unless prices
        flags << { line: number, reason: "Pricing unavailable" }
        next line.except("list_price", "unit_price")
      end

      price, unit, expired = prices
      flags << { line: number, reason: "Expired contract, using list price" } if expired
      list += price * qty
      base += unit * qty
      line.merge("unit_price" => unit.to_f, "list_price" => price.to_f)
    end

    result = { specialist_review_flags: flags, lines: lines }
    unless list.positive? && lines.all? { |line| line.key?("unit_price") }
      return result.merge(net_total: nil, effective_discount_pct: nil)
    end

    net = base * (100 - BigDecimal(draft.fetch("proposed_discount_pct").to_s)) / 100
    result.merge(net_total: net, effective_discount_pct: (list - net) * 100 / list)
  end

  private

  def prices_for(customer, part)
    return if @pricing_unavailable || !@products[part]

    price = BigDecimal(@products[part][:list_price].to_s, exception: false)
    return unless price&.finite? && price.positive?

    contracts = @contracts.fetch([customer, part], [])
    today = @now.to_date
    expired = false
    contracts.each do |row|
      first = Date.iso8601(row[:valid_from].to_s)
      last = Date.iso8601(row[:valid_to].to_s)
      return if last < first
      expired ||= last < today
      next unless today.between?(first, last)

      unit = BigDecimal(row[:contract_price].to_s, exception: false)
      return unless unit&.finite? && unit.positive?
      return [price, unit, false]
    end
    [price, price, expired]
  rescue Date::Error
    nil
  end

  def rows(report, name)
    table = CSV.read(report.join("#{name}.csv"), headers: true, header_converters: :symbol)
    required = name == "products" ? %i[part_number list_price] : %i[customer_id part_number contract_price valid_from valid_to]
    @pricing_unavailable = true unless (required - table.headers).empty?
    table
  rescue SystemCallError, CSV::MalformedCSVError
    @pricing_unavailable = true
    []
  end

  def stale?(timestamp, key)
    Time.iso8601(timestamp.to_s) < @now - RULES[key].hours
  rescue ArgumentError
    true
  end

  def stock_flags(part)
    attempts = 0
    begin
      attempts += 1
      response = request(part)
      return [NOT_FOUND] if response.code == "404"
      raise IOError unless response.code == "200"

      item = JSON.parse(response.body.to_s)
      raise IOError unless item.is_a?(Hash) && item["part_number"] == part
      warehouses = item["warehouses"]
      raise IOError unless warehouses.is_a?(Hash) && warehouses.any? && warehouses.values.all?(Numeric)

      flags = []
      flags << OUT_OF_STOCK if warehouses.values.none?(&:positive?)
      flags << STALE_STOCK if stale?(item["as_of"], "stock_hours")
      flags
    rescue Timeout::Error, SocketError, SystemCallError, IOError, JSON::ParserError, Net::ProtocolError, Net::HTTPBadResponse, OpenSSL::SSL::SSLError
      return [UNAVAILABLE] if attempts >= RULES["stock_attempts"]
      sleep(0.1 * 2**(attempts - 1))
      retry
    end
  end

  def request(part)
    uri = URI("#{@url.chomp("/")}/v1/stock/#{URI.encode_www_form_component(part)}")
    timeout = RULES["timeout_seconds"]
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: timeout,
      read_timeout: timeout, max_retries: 0) { |http| http.get(uri.request_uri) }
  end
end
