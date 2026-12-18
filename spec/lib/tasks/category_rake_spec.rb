require "rails_helper"
require "rake"

RSpec.describe "category:migrate rake task" do
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("category:migrate")
  end

  let(:task) { Rake::Task["category:migrate"] }

  before { task.reenable }

  it "delegates to CategoryMigrations::Migrator and reports the result when a version is given" do
    summary = instance_double(CategoryMigrations::Migrator::Summary, report: nil)
    expect(CategoryMigrations::Migrator).to receive(:call).with("202612_child_marriage").and_return(summary)
    expect(summary).to receive(:report)

    task.invoke("202612_child_marriage")
  end

  it "prints usage and the available versions instead of calling the migrator when none is given" do
    allow(CategoryMigrations::Migrator).to receive(:available_versions).and_return(%w[001_a 002_b])
    expect(CategoryMigrations::Migrator).not_to receive(:call)

    expect { task.invoke }.to output(/Usage:.*category:migrate\[version\].*Available versions:.*001_a.*002_b/m).to_stdout
  end
end
