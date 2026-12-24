# Compares a book with the CSVs exported from Wave's report pages. The files are
# recognized by name: profit-and-loss-detail_START_END.csv,
# balance-sheet-detail_DATE.csv and trial-balance_DATE.csv.
class WaveReconciliation
  Comparison = Data.define(:statement, :line, :wave, :holocron) do
    def match? = wave == holocron
  end

  LONG_TERM_ASSETS = [ "Property, Plant, Equipment", "Depreciation and Amortization", "Other Long-Term Asset" ]

  def initialize(book, directory)
    @book, @directory = book, directory
  end

  def comparisons
    Dir.glob("#{@directory}/{profit-and-loss-detail,balance-sheet-detail,trial-balance}_*.csv").sort.flat_map do |path|
      statement = File.basename(path, ".csv")
      from, to = statement.scan(/\d{4}-\d\d-\d\d/).map(&:to_date)
      wave = wave_lines(path)
      holocron =
        case statement
        when /\Aprofit-and-loss/ then income_statement(from..to)
        when /\Abalance-sheet/ then balance_sheet(from)
        when /\Atrial-balance/ then trial_balance(from)
        end

      # A line that either side lacks counts as zero, so nothing goes unchecked.
      (wave.keys | holocron.keys).map do |line|
        Comparison.new(statement:, line:, wave: wave.fetch(line, 0), holocron: holocron.fetch(line, 0))
      end
    end
  end

  private
    def wave_lines(path)
      CSV.read(path).filter_map { |_, name, *amounts|
        next unless amounts.any? && amounts.all? { it.to_s.match?(/\A-?\$?[\d,]+\.\d\d\z/) }

        amount, credit = amounts.map { it.delete("$,.").to_i }
        [ name.strip.sub(/\AProfit between .*/, "Profit this year"), amount - credit.to_i ]
      }.to_h
    end

    def income_statement(dates)
      statement = @book.income_statement(dates)

      named(statement.revenue).merge(named(statement.expenses)).merge(
        "Total Income" => statement.revenue.values.sum,
        "Gross Profit" => statement.revenue.values.sum,
        "Total Operating Expenses" => statement.expenses.values.sum,
        "Net Profit" => statement.net_income
      )
    end

    def balance_sheet(date)
      sheet = @book.balance_sheet(date)
      cash, other = sheet.assets.partition { |account, _| account.category == "Cash and Bank" }.map(&:to_h)
      long_term, current = other.partition { |account, _| account.category.in?(LONG_TERM_ASSETS) }.map(&:to_h)
      retained = sheet.equity.select { |account, _| account.category.to_s.start_with?("Retained Earnings") }

      [ sheet.assets, sheet.liabilities, sheet.equity ].map { named(it) }.reduce(:merge).merge(
        "Total Cash and Bank" => cash.values.sum,
        "Total Other Current Assets" => current.values.sum,
        "Total Long-term Assets" => long_term.values.sum,
        "Total Assets" => sheet.total_assets,
        "Total Liabilities" => sheet.total_liabilities,
        "Profit for all prior years" => sheet.retained_earnings,
        "Profit this year" => sheet.current_year_earnings,
        "Total Retained Earnings" => retained.values.sum + sheet.retained_earnings + sheet.current_year_earnings,
        "Total Equity" => sheet.total_equity
      )
    end

    # Wave shows debits and credits in separate columns; here credits are negative.
    def trial_balance(date)
      sheet = @book.balance_sheet(date)
      year = @book.income_statement(date.beginning_of_year..date)
      debits = named(sheet.assets).merge(named(year.expenses)).merge(
        "Total Assets" => sheet.total_assets,
        "Total Expenses" => year.expenses.values.sum
      )
      credits = [ sheet.liabilities, sheet.equity, year.revenue ].map { named(it) }.reduce(:merge).merge(
        "Total Liabilities" => sheet.total_liabilities,
        "Profit for all prior years" => sheet.retained_earnings,
        "Total Equity" => sheet.equity.values.sum + sheet.retained_earnings,
        "Total Income" => year.revenue.values.sum
      )

      debits.merge(credits.transform_values(&:-@))
    end

    def named(balances) = balances.transform_keys(&:name)
end
