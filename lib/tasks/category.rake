require "category_migrations/migrator"

# Usage: rails "category:migrate[version]"
# Example:
#   bundle exec rake category:migrate["202612_child_marriage"]
#
# `version` is a folder name under lib/tasks/data/category_migrations/,
# containing a category.yml plus any image/audio files it references.

namespace :category do
  desc "Run a category migration batch from lib/tasks/data/category_migrations (pass the version folder name)"
  task :migrate, [:version] => :environment do |_, args|
    version = args[:version]

    if version.blank?
      puts 'Usage: rails "category:migrate[version]"'
      puts "Available versions:"
      CategoryMigrations::Migrator.available_versions.each { |name| puts "  #{name}" }
      next
    end

    CategoryMigrations::Migrator.call(version).report
  end
end
