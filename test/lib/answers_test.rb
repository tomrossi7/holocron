require "test_helper"

class AnswersTest < ActiveSupport::TestCase
  test "no answer finds or lists a book outside those given" do
    answers = Answers.new(Book.where(id: books(:studio)))
    year = { from: Date.new(2024, 1, 1), to: Date.new(2024, 12, 31) }

    assert_equal [ "Studio" ], answers.books[:books].pluck(:name)
    { accounts: {}, entries: {}, income_statement: year, balance_sheet: {}, feed_entries: {}, reconciliations: {} }.each do |answer, options|
      [ "Rental", books(:rental).id.to_s ].each do |book|
        error = assert_raises(Answers::Error, "#{answer} found #{book}") { answers.public_send(answer, book:, **options) }
        assert_equal [ "Studio" ], error.details[:books]
      end
    end
  end
end
