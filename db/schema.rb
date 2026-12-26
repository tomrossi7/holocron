# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_26_130000) do
  create_table "accounts", force: :cascade do |t|
    t.integer "book_id", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.string "category"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id", "name"], name: "index_accounts_on_book_id_and_name", unique: true
    t.index ["book_id"], name: "index_accounts_on_book_id"
    t.index ["id", "book_id"], name: "index_accounts_on_id_and_book_id", unique: true
    t.check_constraint "kind IN ('asset', 'liability', 'equity', 'revenue', 'expense')", name: "kind_is_known"
  end

  create_table "books", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_books_on_name", unique: true
  end

  create_table "feed_entries", force: :cascade do |t|
    t.integer "book_id", null: false
    t.integer "account_id", null: false
    t.integer "posting_id"
    t.string "import_id", null: false
    t.date "date", null: false
    t.string "description", null: false
    t.bigint "amount_cents", null: false
    t.string "source", null: false
    t.string "external_id"
    t.json "metadata"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["account_id", "date"], name: "index_feed_entries_on_account_id_and_date"
    t.index ["account_id", "source", "external_id"], name: "index_feed_entries_on_account_id_and_source_and_external_id", unique: true
    t.index ["book_id"], name: "index_feed_entries_on_book_id"
    t.index ["import_id"], name: "index_feed_entries_on_import_id"
    t.index ["posting_id"], name: "index_feed_entries_on_posting_id", unique: true
    t.check_constraint "typeof(amount_cents) = 'integer' AND amount_cents <> 0", name: "amount_cents_is_a_nonzero_integer"
  end

  create_table "journal_entries", force: :cascade do |t|
    t.integer "book_id", null: false
    t.date "date", null: false
    t.string "description", null: false
    t.text "notes"
    t.string "source"
    t.string "external_id"
    t.text "source_record"
    t.string "recorded_by"
    t.string "edited_by"
    t.boolean "voided", default: false, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "book_id, COALESCE(source, ''), external_id", name: "index_journal_entries_on_external_id", unique: true
    t.index ["book_id", "date"], name: "index_journal_entries_on_book_id_and_date"
    t.index ["book_id"], name: "index_journal_entries_on_book_id"
    t.index ["id", "book_id"], name: "index_journal_entries_on_id_and_book_id", unique: true
    t.check_constraint "typeof(voided) = 'integer' AND voided IN (0, 1)", name: "voided_is_a_boolean"
  end

  create_table "postings", force: :cascade do |t|
    t.integer "book_id", null: false
    t.integer "journal_entry_id", null: false
    t.integer "account_id", null: false
    t.bigint "amount_cents", null: false
    t.string "description"
    t.integer "reconciliation_id"
    t.index ["account_id"], name: "index_postings_on_account_id"
    t.index ["book_id"], name: "index_postings_on_book_id"
    t.index ["id", "account_id", "amount_cents"], name: "index_postings_on_id_and_account_id_and_amount_cents", unique: true
    t.index ["journal_entry_id"], name: "index_postings_on_journal_entry_id"
    t.index ["reconciliation_id"], name: "index_postings_on_reconciliation_id"
    t.check_constraint "typeof(amount_cents) = 'integer'", name: "amount_cents_is_an_integer"
  end

  create_table "reconciliations", force: :cascade do |t|
    t.integer "account_id", null: false
    t.date "date", null: false
    t.bigint "reported_balance_cents", null: false
    t.string "source", null: false
    t.string "recorded_by", null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "date"], name: "index_reconciliations_on_account_id_and_date", unique: true
    t.index ["id", "account_id"], name: "index_reconciliations_on_id_and_account_id", unique: true
    t.check_constraint "typeof(reported_balance_cents) = 'integer'", name: "reported_balance_cents_is_an_integer"
  end

  add_foreign_key "accounts", "books"
  add_foreign_key "feed_entries", "accounts", column: ["account_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "feed_entries", "books"
  add_foreign_key "feed_entries", "postings", column: ["posting_id", "account_id", "amount_cents"], primary_key: ["id", "account_id", "amount_cents"]
  add_foreign_key "journal_entries", "books"
  add_foreign_key "postings", "accounts", column: ["account_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "postings", "books"
  add_foreign_key "postings", "journal_entries", column: ["journal_entry_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "postings", "reconciliations", column: ["reconciliation_id", "account_id"], primary_key: ["id", "account_id"]
  add_foreign_key "reconciliations", "accounts"
end
