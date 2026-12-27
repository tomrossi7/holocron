require "test_helper"

class AnswersTest < ActiveSupport::TestCase
  test "no answer finds or lists a book outside those given" do
    answers = Answers.new(Book.where(id: books(:studio)))
    year = { from: Date.new(2024, 1, 1), to: Date.new(2024, 12, 31) }

    assert_equal [ "Studio" ], answers.books[:books].pluck(:name)
    { accounts: {}, entries: {}, income_statement: year, balance_sheet: {}, feed_entries: {}, reconciliations: {} }.each do |answer, options|
      error = assert_raises(Answers::Error, "#{answer} found it") { answers.public_send(answer, book_id: books(:rental).id, **options) }
      assert_match "No book has the id", error.message
    end
  end
end
