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

  test "importing again leaves edited and voided entries alone" do
    edited, voided = [ "101", "102" ].map { @book.journal_entries.find_by!(external_id: it) }
    assert edited.edit(version: 0, edited_by: users(:owner), date: "2020-01-01")
    assert voided.edit(version: 0, edited_by: users(:owner), voided: true)

    assert_no_changes(-> { JournalEntry.order(:id).map(&:attributes) }) { WaveImport.new(@book, "#{@directory}/accounting.csv").call }
  end

  test "import stops at rows it cannot post exactly" do
    header, row = File.readlines("#{@directory}/accounting.csv", chomp: true).first(2)
    fields = CSV.parse("#{header}\n#{row}", headers: true, liberal_parsing: true).first.to_h.transform_keys { it.delete_prefix("\uFEFF") }
    debit, credit = "Debit Amount (Two Column Approach)", "Credit Amount (Two Column Approach)"

    [
      [ {}, { debit => "10.009", credit => nil }, { debit => nil, credit => "10.009" } ],
      [ {}, { debit => "$100.00", credit => nil }, { debit => nil, credit => "$100.00" } ],
      [ { "Transaction ID" => nil }, { debit => "1.00", credit => nil }, { debit => nil, credit => "1.00" } ],
      [ { "Account Group" => "Expense", "Account Name" => "Bank" }, { debit => "1.00", credit => nil }, { debit => nil, credit => "1.00" } ]
    ].each do |change, *amounts|
      Tempfile.create do |file|
        rows = amounts.map { fields.merge({ "Transaction ID" => "new" }, change, it) }
        file.write CSV.generate { |csv| csv << fields.keys; rows.each { |fields| csv << fields.values } }
        file.flush

        assert_no_difference("JournalEntry.count") { assert_raises(ArgumentError) { WaveImport.new(@book, file.path).call } }
      end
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

  test "reconciliation handles an equity account without a category" do
    @book.journal_entries.create!(date: "2024-02-03", description: "Not in Wave", postings_attributes: [
      { account: @book.accounts.find_by!(name: "Bank"), amount_cents: 1 },
      { account: @book.accounts.create!(name: "Gift", kind: :equity), amount_cents: -1 }
    ])

    assert_includes WaveReconciliation.new(@book, @directory).comparisons.reject(&:match?).map(&:line), "Gift"
  end
end
