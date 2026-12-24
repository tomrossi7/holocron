# Posts the file from Wave's "Export all transactions as CSV" to a book.
# Transactions that were already imported are skipped.
class WaveImport
  KINDS = {
    "Asset" => "asset", "Liability" => "liability", "Equity" => "equity", "Income" => "revenue", "Expense" => "expense"
  }

  def initialize(book, path)
    @book, @path = book, path
  end

  def call
    transactions = CSV.read(@path, headers: true, encoding: "bom|utf-8").group_by { it["Transaction ID"] }

    JournalEntry.transaction do
      transactions.except(*@book.journal_entries.pluck(:external_id)).each { |id, rows| post(id, rows) }
    end
  end

  private
    def post(id, rows)
      @book.journal_entries.create!(
        external_id: id,
        date: rows.first["Transaction Date"],
        description: rows.first["Transaction Description"],
        notes: rows.first["Notes / Memo"],
        postings_attributes: rows.map { |row|
          { account: account(row), amount_cents: amount_cents(row), description: row["Transaction Line Description"] }
        }
      )
    end

    def account(row)
      @book.accounts
        .create_with(kind: KINDS.fetch(row["Account Group"]), category: row["Account Type"])
        .find_or_create_by!(name: row["Account Name"])
    end

    def amount_cents(row)
      cents(row["Debit Amount (Two Column Approach)"]) - cents(row["Credit Amount (Two Column Approach)"])
    end

    def cents(amount)
      (amount.to_s.delete(",").to_d * 100).to_i
    end
end
