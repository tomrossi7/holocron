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

ActiveRecord::Schema[8.2].define(version: 2026_12_29_120000) do
  create_table "accounts", force: :cascade do |t|
    t.integer "book_id", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "book_id, lower(name)", name: "index_accounts_on_book_id_and_lower_name", unique: true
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
    t.boolean "voided", default: false, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "recorded_by_id", null: false
    t.integer "edited_by_id"
    t.index ["book_id", "date"], name: "index_journal_entries_on_book_id_and_date"
    t.index ["book_id", "source", "external_id"], name: "index_journal_entries_on_book_id_and_source_and_external_id", unique: true
    t.index ["book_id"], name: "index_journal_entries_on_book_id"
    t.index ["edited_by_id"], name: "index_journal_entries_on_edited_by_id"
    t.index ["id", "book_id"], name: "index_journal_entries_on_id_and_book_id", unique: true
    t.index ["recorded_by_id"], name: "index_journal_entries_on_recorded_by_id"
    t.check_constraint "typeof(voided) = 'integer' AND voided IN (0, 1)", name: "voided_is_a_boolean"
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.integer "resource_owner_id", null: false
    t.integer "application_id", null: false
    t.integer "access_token_id"
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.text "resource"
    t.index ["access_token_id"], name: "index_oauth_access_grants_on_access_token_id"
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.integer "resource_owner_id", null: false
    t.integer "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.string "refresh_token_scopes"
    t.datetime "refresh_token_revoked_at"
    t.text "resource"
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["previous_refresh_token", "created_at"], name: "index_oauth_access_tokens_on_previous_refresh_token"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.datetime "client_id_metadata_materialized_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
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

  create_table "sessions", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  add_foreign_key "accounts", "books"
  add_foreign_key "feed_entries", "accounts", column: ["account_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "feed_entries", "books"
  add_foreign_key "feed_entries", "postings", column: ["posting_id", "account_id", "amount_cents"], primary_key: ["id", "account_id", "amount_cents"]
  add_foreign_key "journal_entries", "books"
  add_foreign_key "journal_entries", "users", column: "edited_by_id"
  add_foreign_key "journal_entries", "users", column: "recorded_by_id"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_grants", "users", column: "resource_owner_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "users", column: "resource_owner_id"
  add_foreign_key "postings", "accounts", column: ["account_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "postings", "books"
  add_foreign_key "postings", "journal_entries", column: ["journal_entry_id", "book_id"], primary_key: ["id", "book_id"]
  add_foreign_key "postings", "reconciliations", column: ["reconciliation_id", "account_id"], primary_key: ["id", "account_id"]
  add_foreign_key "reconciliations", "accounts"
  add_foreign_key "sessions", "users"
end
