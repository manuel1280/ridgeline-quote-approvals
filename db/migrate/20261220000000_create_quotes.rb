class CreateQuotes < ActiveRecord::Migration[8.1]
  def change
    create_table :quotes do |t|
      t.string :draft_id, null: false, index: { unique: true }
      t.string :rfq_id, null: false, index: true
      t.datetime :received_at, null: false
      t.json :draft, null: false
      t.json :result, null: false
      t.string :status, null: false
      t.json :audit, null: false, default: []
    end
  end
end
