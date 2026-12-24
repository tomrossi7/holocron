require "test_helper"

class WaveTest < ActiveSupport::TestCase
  setup do
    @book = Book.create!(name: "Imported")
    @directory = file_fixture("wave").to_s
    WaveImport.new(@book, "#{@directory}/accounting.csv").call
  end

  test "import keeps each transaction's dates, details and account types" do
    entry = @book.journal_entries.find_by!(external_id: "102")

    assert_equal [ Date.new(2023, 6, 1), "Payout" ], [ entry.date, entry.description ]
    assert_equal [ [ "Bank", 970_55, nil ], [ "Fees", 29_45, "Card fees" ], [ "Sales", -1_000_00, nil ] ],
      entry.postings.map { [ it.account.name, it.amount_cents, it.description ] }
    assert_equal "Wire 42", @book.journal_entries.find_by!(external_id: "101").notes
    assert_equal [ "asset", "Other Long-Term Asset" ], @book.accounts.find_by!(name: "Fund").values_at(:kind, :category)
  end

  test "importing again adds nothing" do
    assert_no_difference [ "JournalEntry.count", "Posting.count", "Account.count" ] do
      WaveImport.new(@book, "#{@directory}/accounting.csv").call
    end
  end

  test "reconciliation matches Wave's statements, then catches a difference" do
    comparisons = WaveReconciliation.new(@book, @directory).comparisons
    assert_equal 3, comparisons.map(&:statement).uniq.size
    assert_empty comparisons.reject(&:match?)

    @book.journal_entries.create!(date: "2024-02-03", description: "Not in Wave", postings_attributes: [
      { account: @book.accounts.find_by!(name: "Bank"), amount_cents: 1 },
      { account: @book.accounts.find_by!(name: "Sales"), amount_cents: -1 }
    ])
    assert_equal [ "balance-sheet-detail_2024-02-29", "trial-balance_2024-02-29" ],
      WaveReconciliation.new(@book, @directory).comparisons.reject(&:match?).map(&:statement).uniq
  end
end
