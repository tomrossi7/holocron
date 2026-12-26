class AddReconciliations < ActiveRecord::Migration[8.1]
  def change
    create_table :reconciliations do |t|
      t.references :account, null: false, foreign_key: true, index: false
      t.date :date, null: false
      t.bigint :reported_balance_cents, null: false
      t.string :source, null: false
      t.string :recorded_by, null: false
      t.integer :lock_version, null: false, default: 0
      t.timestamps

      t.index [ :account_id, :date ], unique: true
      t.index [ :id, :account_id ], unique: true
      t.check_constraint "typeof(reported_balance_cents) = 'integer'", name: "reported_balance_cents_is_an_integer"
    end

    add_reference :postings, :reconciliation
    # Including the account stops a posting from joining another account's reconciliation.
    add_foreign_key :postings, :reconciliations, column: [ :reconciliation_id, :account_id ], primary_key: [ :id, :account_id ]
  end
end
