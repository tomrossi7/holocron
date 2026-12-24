class CreateFeedEntries < ActiveRecord::Migration[8.1]
  def up
    create_table :feed_entries do |t|
      t.references :book, null: false, foreign_key: true
      t.references :account, null: false, index: false
      t.string :import_id, null: false, index: true
      t.date :date, null: false
      t.string :description, null: false
      t.bigint :amount_cents, null: false
      t.string :source, null: false
      t.string :external_id
      t.json :metadata
      t.datetime :created_at, null: false

      t.index [ :account_id, :date ]
      t.index [ :account_id, :source, :external_id ], unique: true
      t.foreign_key :accounts, column: [ :account_id, :book_id ], primary_key: [ :id, :book_id ]
      t.check_constraint "typeof(amount_cents) = 'integer' AND amount_cents <> 0", name: "feed_amount_cents_is_a_nonzero_integer"
    end

    execute <<~SQL
      CREATE TRIGGER feed_entries_never_change BEFORE UPDATE ON feed_entries
      BEGIN SELECT RAISE(ABORT, 'feed entries never change'); END
    SQL
  end

  def down
    drop_table :feed_entries
  end
end
