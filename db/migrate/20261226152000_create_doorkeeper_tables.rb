# Doorkeeper's own migrations in one: doorkeeper:migration, doorkeeper:pkce, doorkeeper:resource_indicators
# and doorkeeper:client_id_metadata_documents. Grants and tokens belong to a user.
class CreateDoorkeeperTables < ActiveRecord::Migration[8.2]
  def change
    create_table :oauth_applications do |t|
      t.string :name, null: false
      t.string :uid, null: false
      t.string :secret, null: false
      t.text :redirect_uri, null: false
      t.string :scopes, null: false, default: ""
      t.boolean :confidential, null: false, default: true
      t.datetime :client_id_metadata_materialized_at
      t.timestamps

      t.index :uid, unique: true
    end

    create_table :oauth_access_tokens do |t|
      t.references :resource_owner, null: false, foreign_key: { to_table: :users }
      t.references :application, null: false, foreign_key: { to_table: :oauth_applications }
      t.string :token, null: false
      t.string :refresh_token
      t.integer :expires_in
      t.string :scopes
      t.datetime :created_at, null: false
      t.datetime :revoked_at
      t.string :previous_refresh_token, null: false, default: ""
      t.string :refresh_token_scopes
      t.datetime :refresh_token_revoked_at
      t.text :resource

      t.index :token, unique: true
      t.index :refresh_token, unique: true
      t.index %i[ previous_refresh_token created_at ], name: "index_oauth_access_tokens_on_previous_refresh_token"
    end

    create_table :oauth_access_grants do |t|
      t.references :resource_owner, null: false, foreign_key: { to_table: :users }
      t.references :application, null: false, foreign_key: { to_table: :oauth_applications }
      t.references :access_token
      t.string :token, null: false
      t.integer :expires_in, null: false
      t.text :redirect_uri, null: false
      t.string :scopes, null: false, default: ""
      t.datetime :created_at, null: false
      t.datetime :revoked_at
      t.string :code_challenge
      t.string :code_challenge_method
      t.text :resource

      t.index :token, unique: true
    end
  end
end
