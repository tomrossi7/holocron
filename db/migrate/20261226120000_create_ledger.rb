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
      t.check_constraint "kind IN ('asset', 'liability', 'equity', 'revenue', 'expense')", name: "kind_is_known"
    end

    create_table :journal_entries do |t|
      t.references :book, null: false, foreign_key: true
      t.date :date, null: false
      t.string :description, null: false
      t.text :notes
      t.string :source
      t.string :external_id
      t.text :source_record
      t.string :recorded_by
      t.string :edited_by
      t.boolean :voided, null: false, default: false
      t.integer :lock_version, null: false, default: 0
      t.timestamps

      t.index [ :book_id, :date ]
      t.index [ :id, :book_id ], unique: true
      # Two sources can use the same id. SQL treats nulls as different from each other,
      # so without COALESCE the ids of entries that have no source could repeat.
      t.index "book_id, COALESCE(source, ''), external_id", unique: true, name: "index_journal_entries_on_external_id"
      t.check_constraint "typeof(voided) = 'integer' AND voided IN (0, 1)", name: "voided_is_a_boolean"
    end

    # Including book_id in both foreign keys stops a posting from joining an entry
    # in one book to an account in another.
    create_table :postings do |t|
      t.references :book, null: false, foreign_key: true
      t.references :journal_entry, null: false
      t.references :account, null: false
      t.bigint :amount_cents, null: false
      t.string :description

      t.index [ :id, :account_id, :amount_cents ], unique: true
      t.foreign_key :journal_entries, column: [ :journal_entry_id, :book_id ], primary_key: [ :id, :book_id ]
      t.foreign_key :accounts, column: [ :account_id, :book_id ], primary_key: [ :id, :book_id ]
      # SQLite would otherwise store a fraction of a cent in an integer column.
      t.check_constraint "typeof(amount_cents) = 'integer'", name: "amount_cents_is_an_integer"
    end

    create_table :feed_entries do |t|
      t.references :book, null: false, foreign_key: true
      t.references :account, null: false, index: false
      t.references :posting, index: { unique: true }
      t.string :import_id, null: false, index: true
      t.date :date, null: false
      t.string :description, null: false
      t.bigint :amount_cents, null: false
      t.string :source, null: false
      t.string :external_id
      t.json :metadata
      t.integer :lock_version, null: false, default: 0
      t.datetime :created_at, null: false

      t.index [ :account_id, :date ]
      t.index [ :account_id, :source, :external_id ], unique: true
      t.foreign_key :accounts, column: [ :account_id, :book_id ], primary_key: [ :id, :book_id ]
      # Including the account and amount stops either from changing while the posting is matched.
      t.foreign_key :postings, column: [ :posting_id, :account_id, :amount_cents ], primary_key: [ :id, :account_id, :amount_cents ]
      t.check_constraint "typeof(amount_cents) = 'integer' AND amount_cents <> 0", name: "amount_cents_is_a_nonzero_integer"
    end
  end
end
