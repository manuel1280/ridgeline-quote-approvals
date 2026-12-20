namespace :quotes do
  desc "Review drafts and export routing results"
  task :process, [:input] => :environment do |_, args|
    now = QuoteReviewer.now
    reviewer = QuoteReviewer.new(now: now)
    router = QuoteRouter.new(now: now)
    input = args[:input] || Rails.root.join("data/draft_quotes.json")
    drafts = JSON.parse(File.read(input)).fetch("drafts")
    results = {}
    drafts.sort_by { |draft| Time.iso8601(draft.fetch("created_at")) }.each do |draft|
      quote = Quote.ingest(draft, reviewer: reviewer, router: router, now: now)
      results[quote.draft_id] = quote.result.except("lines")
    end
    path = Rails.root.join(ENV.fetch("OUTPUT_PATH", "outputs/routing_results.json"))
    FileUtils.mkdir_p(path.dirname)
    File.write(path, JSON.pretty_generate(drafts.map { |d| results.fetch(d["draft_id"]) }) + "\n")
    puts "Wrote #{drafts.size} results to #{path}"
  end
end
