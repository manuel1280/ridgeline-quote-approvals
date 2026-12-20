# Ridgeline Quote Approvals

## Repository

[manuel1280/ridgeline-quote-approvals](https://github.com/manuel1280/ridgeline-quote-approvals)

## How to Run

- Use Ruby 4.0.10, Bundler, SQLite and Python 3.9 or later.
- For the demo, unpack the [sample data pack](https://fsl-assessment-public-files.s3.amazonaws.com/fde-challenge/data-pack_platform.zip) into `data/` so it contains `draft_quotes.json`, `reporting_db/`, `mock_stock_api.py` and `stock_fixture.json`. Tests use their own fixtures.
- Run these commands from the repository root. Leave each server running in its own terminal.

```sh
# Terminal 1 — install dependencies, prepare SQLite and start Rails
bundle install
bin/rails db:prepare
bin/rails server

# Terminal 2 — start the mock stock API on port 8080
MOCK_FAILURE_RATE=0 python3 data/mock_stock_api.py

# Terminal 3 — process drafts, list quotes as a specialist and run Minitest
bin/rails quotes:process
curl -H 'X-User-Id: S01' http://localhost:3000/quotes
bin/rails test
```

- The task saves quotes in SQLite and writes [routing results](outputs/routing_results.json) in input order. The file reports the routing decision. Use the API for the current approval stage.
- Optional shell variables are listed in [.env.example](.env.example). Export them before starting the relevant process. Rails does not load this file automatically.
- `STOCK_API_URL` defaults to `http://localhost:8080`. `OUTPUT_PATH` defaults to `outputs/routing_results.json`.
- `QUOTE_NOW` defaults to `2026-10-12T09:30:00-05:00` for the sample. Use an ISO 8601 timestamp with an offset to simulate another time. Audit events use the actual clock.

## Approach

- **Key decision.** Route on the effective discount. For DQ-24107, contract pricing raises the effective discount from the proposed 12% to 15.38%, triggering regional approval.
- `QuoteReviewer` reads the nightly CSV export. It uses the customer’s contract price from the start date through the end date. Otherwise it uses list price and flags any expired contract.
- For each line, `QuoteReviewer` calls `GET /v1/stock/{part_number}` on the mock stock API. It flags a missing part or a part with no positive quantity in any warehouse.
- The proposed discount applies to the sum of unit prices times quantities. Effective discount is `100 × (1 − net total / total at list price)`. Routing happens before rounding.
- `QuoteRouter` reads the customer’s region and approver directory. [The rules file](config/quote_rules.yml) sets the thresholds. Above 25% goes to the VP. Otherwise, above 15% or at least $25,000 net goes to the regional manager. The rest need only a specialist.
- An absent approver’s backup takes over. A missing approver or circular backup chain blocks approval and flags the quote.
- A specialist reviews every original draft. Escalations require the assigned approver’s decision and then final specialist sign-off. The API does not send quotes to customers.
- Use `POST /quotes/:draft_id/approve` or `POST /quotes/:draft_id/reject`. SQLite stores the actor, action, timestamp and before/after status, including denied decision attempts on existing quotes.
- **Editing stub.** `PATCH /quotes/:draft_id` returns 501. Production edits would create a new version, record changed fields, reprice, recheck stock, reroute and restart approvals.

## Reliability

- Stock checks use one GET per line, two-second connection and read timeouts, and up to three attempts. Retries wait 0.1 and 0.2 seconds. A 404 flags the missing part immediately.
- Exhausted retries flag stock as unavailable. Stock older than 24 hours or a reporting export older than 36 hours also needs specialist confirmation with `{"confirm_data":true}`. Missing prices block approval.
- Confidence below 0.85 flags the line. For missing or out-of-stock parts, approve a backorder per affected line, for example `{"stock_resolutions":{"3":"backorder"}}`. Reject for `substitute` or `remove` and submit a newly priced draft.
- The same RFQ and matching part, quantity and unit combinations within 24 hours count as a duplicate regardless of line order. `duplicate_of` points to the original. No second approval starts.
- Reruns refresh unchanged drafts still awaiting their first specialist review. They preserve later decisions. A changed draft with the same ID raises an error.
- **Demo identity.** The API trusts `X-User-Id` and looks up the role in the CSV. Specialists can list all quotes. Other known users see only their assigned quotes. Only a specialist or the assigned approver can act at their respective step.

## Production

Proposed deployment inside Ridgeline’s private network. Only a person enters approved quotes in SAP.

```mermaid
flowchart LR
  Drafts["Draft feed"] --> Worker["Quote processing worker"]
  Worker -->|Read only| Report["Ridgeline reporting database"]
  Worker -->|GET only| Stock["Ridgeline stock API"]
  Worker --> Store[("PostgreSQL")]
  API["Rails approval API"] <--> Store
  Reviewers["Specialists and assigned approvers"] -->|Review and decide| API
  API -->|Approved quote| Operator["Order entry specialist"]
  Operator -->|Manual entry| SAP["SAP"]
```

- **Deployment.** Run Rails and a queue worker in private containers. Replace the sample files and mock server with the draft feed, read-only reporting access and the hourly stock API. Give neither service SAP credentials or network access to SAP.
- **Access and audit.** Replace the trusted header with corporate SSO and verified roles. Store quote versions and append-only audit events in PostgreSQL. Make draft ingestion idempotent and retry failed jobs.
- **Monitoring.** Track median and 95th-percentile time from draft receipt to final approval, time at each stage, overdue quotes, stock failures, export age and blocked routes.
- **Rules.** Today the app loads YAML when the reviewer class loads. In production, authorized staff would validate and publish versioned rules without a code release. Record the version used for each decision.
- **Two more weeks.** Build the specialist editing workflow, test concurrent approvals and worker recovery, and pilot the manual SAP handoff with one region.
