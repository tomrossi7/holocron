class CreateLedger < ActiveRecord::Migration[8.1]
  def change
    create_table :books do |t|
      t.string :name, null: false, index: { unique: true }
      t.timestamps
    end

    create_table :accounts do |t|
      t.references :book, null: false, foreign_key: true
      t.string :name, null: false
      t.string :kind, null: false
      t.string :category
      t.timestamps

      t.index [ :book_id, :name ], unique: true
      t.index [ :id, :book_id ], unique: true
      t.check_constraint "kind IN ('asset', 'liability', 'equity', 'revenue', 'expense')"
    end

    create_table :journal_entries do |t|
      t.references :book, null: false, foreign_key: true
      t.date :date, null: false
      t.string :description, null: false
      t.text :notes
      t.string :external_id
      t.boolean :posted, null: false, default: false
      t.datetime :created_at, null: false

      t.index [ :book_id, :date ]
      t.index [ :book_id, :external_id ], unique: true
      t.index [ :id, :book_id ], unique: true
    end

    # Including book_id in both foreign keys stops a posting from joining an entry
    # in one book to an account in another.
    create_table :postings do |t|
      t.references :book, null: false, foreign_key: true
      t.references :journal_entry, null: false
      t.references :account, null: false
      t.bigint :amount_cents, null: false
      t.string :description

      t.foreign_key :journal_entries, column: [ :journal_entry_id, :book_id ], primary_key: [ :id, :book_id ]
      t.foreign_key :accounts, column: [ :account_id, :book_id ], primary_key: [ :id, :book_id ]
    end
  end
end
