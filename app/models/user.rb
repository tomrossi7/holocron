# Someone who can sign in. Every user can read every book.
class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :access_grants, class_name: "Doorkeeper::AccessGrant", foreign_key: :resource_owner_id, dependent: :delete_all
  has_many :access_tokens, class_name: "Doorkeeper::AccessToken", foreign_key: :resource_owner_id, dependent: :delete_all

  normalizes :email_address, with: -> { it.strip.downcase }

  # The sign-in page is all that stands between the internet and the books.
  validates :password, length: { minimum: 12 }, allow_nil: true
end
