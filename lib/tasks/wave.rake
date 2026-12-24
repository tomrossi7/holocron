namespace :wave do
  desc "Import Wave's transaction export: wave:import['Book name',path/to/accounting.csv]"
  task :import, [ :book, :path ] => :environment do |_, args|
    book = Book.find_or_create_by!(name: args.book)
    WaveImport.new(book, args.path).call
    puts "#{book.name}: #{book.journal_entries.count} entries, #{book.postings.count} postings"
  end

  desc "Compare a book with Wave's exported statements: wave:reconcile['Book name',path/to/directory]"
  task :reconcile, [ :book, :directory ] => :environment do |_, args|
    comparisons = WaveReconciliation.new(Book.find_by!(name: args.book), args.directory).comparisons
    abort "No Wave statements found in #{args.directory}" if comparisons.empty?
    differences = comparisons.reject(&:match?)

    puts "# #{args.book}: Holocron compared with Wave", ""
    puts "| Statement | Files | Figures | Differences |", "| --- | --- | --- | --- |"
    comparisons.group_by { it.statement[/\A[a-z-]+/] }.each do |type, group|
      puts "| #{type.tr("-", " ").capitalize} | #{group.map(&:statement).uniq.size} | #{group.size} | #{group.count { !it.match? }} |"
    end
    puts ""
    differences.each do |difference|
      wave, holocron = [ difference.wave, difference.holocron ].map { ActiveSupport::NumberHelper.number_to_currency(it / 100r) }
      puts "- #{difference.statement}, #{difference.line}: Wave #{wave}, Holocron #{holocron}"
    end
  end
end
