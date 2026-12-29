class MakeAccountNamesUniqueWhateverTheirCase < ActiveRecord::Migration[8.2]
  def change
    remove_index :accounts, [ :book_id, :name ], unique: true
    add_index :accounts, "book_id, lower(name)", unique: true, name: "index_accounts_on_book_id_and_lower_name"
  end
end
