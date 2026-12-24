ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # post "2024-01-15", checking: 100_00, subscriptions: -100_00
    def post(date, book: books(:studio), **amounts)
      book.journal_entries.create!(date:, description: "Test entry", postings_attributes: amounts.map { |name, cents|
        { account: accounts(name), amount_cents: cents }
      })
    end
  end
end
