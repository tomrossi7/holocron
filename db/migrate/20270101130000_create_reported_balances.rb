class CreateReportedBalances < ActiveRecord::Migration[8.2]
  def change
    create_table :reported_balances do |t|
      t.references :account, null: false, foreign_key: true, index: false
      t.references :recorded_by, null: false, foreign_key: { to_table: :users }
      t.date :date, null: false
      t.bigint :balance_cents, null: false
      t.string :source, null: false
      t.text :notes
      t.integer :lock_version, null: false, default: 0
      t.timestamps

      t.index [ :account_id, :date ], unique: true
      t.check_constraint "typeof(balance_cents) = 'integer'", name: "balance_cents_is_an_integer"
    end
  end
end
