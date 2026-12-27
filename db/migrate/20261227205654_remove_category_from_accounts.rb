class RemoveCategoryFromAccounts < ActiveRecord::Migration[8.2]
  def change
    remove_column :accounts, :category, :string
  end
end
