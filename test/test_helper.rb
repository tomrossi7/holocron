ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require_relative "test_helpers/session_test_helper"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # post "2024-01-15", checking: 100_00, subscriptions: -100_00
    # Sets up the books, so it calls every earlier entry a different transaction.
    def post(date, book: books(:studio), **amounts)
      book.journal_entries.create!(date:, description: "Test entry", notes: "From the receipt", recorded_by: users(:owner), distinct_from: book.journal_entry_ids, postings_attributes: amounts.map { |name, cents|
        { account: accounts(name), amount_cents: cents }
      })
    end

    def edit(entry, version: entry.reload.lock_version, edited_by: users(:owner), **) = entry.edit(version:, edited_by:, **)

    def assert_database_refuses(message, &change)
      error = assert_raises(ActiveRecord::StatementInvalid) { ApplicationRecord.transaction(requires_new: true, &change) }
      assert_match message, error.message
    end

    def with_new(klass, stand_in)
      klass.define_singleton_method(:new) { |*, **| stand_in }
      yield
    ensure
      klass.singleton_class.remove_method(:new)
    end
  end
end

class ActionDispatch::IntegrationTest
  setup { host! URI(Rails.configuration.x.url).authority }

  def logged
    log = StringIO.new
    Rails.logger.broadcast_to(logger = ActiveSupport::Logger.new(log))
    yield
    log.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  def mcp(token, method, **params)
    post mcp_path, params: { jsonrpc: "2.0", id: 1, method:, params: }, as: :json,
      headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json, text/event-stream" }
  end
end
