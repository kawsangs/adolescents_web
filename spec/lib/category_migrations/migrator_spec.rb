require "rails_helper"
require "category_migrations/migrator"

RSpec.describe CategoryMigrations::Migrator do
  around do |example|
    Dir.mktmpdir do |dir|
      @root_dir = Pathname.new(dir)
      example.run
    end
  end

  let(:root_dir) { @root_dir }

  def write_category_yml(version, content)
    version_dir = root_dir.join(version).tap(&:mkpath)
    version_dir.join("category.yml").write(content.to_yaml)
  end

  def write_asset(version, filename)
    path = root_dir.join(version, filename)
    FileUtils.mkdir_p(path.dirname)
    FileUtils.touch(path)
  end

  def run(version)
    described_class.call(version, root_dir:)
  end

  describe ".available_versions" do
    it "lists version folders that contain a category.yml, sorted" do
      write_category_yml("002_other", { "categories" => [] })
      write_category_yml("001_first", { "categories" => [] })
      FileUtils.mkdir_p(root_dir.join("not_a_version")) # no category.yml - ignored

      expect(described_class.available_versions(root_dir:)).to eq(%w[001_first 002_other])
    end
  end

  describe "#call" do
    it "wraps the steps in a Category transaction" do
      write_category_yml("001_test", { "categories" => [{ "code" => "root_code", "name" => "Root" }] })

      expect(Category).to receive(:transaction).at_least(:once).and_call_original

      run("001_test")
    end

    context "creating new categories" do
      it "creates a root and its child with the given attributes, parent before child" do
        write_category_yml("001_test", {
          "categories" => [
            { "code" => "root_code", "name" => "Root", "description" => "desc", "tag_list" => "a, b" },
            { "code" => "child_code", "name" => "Child", "parent_code" => "root_code" }
          ]
        })

        summary = run("001_test")

        root = Category.find_by!(code: "root_code")
        child = Category.find_by!(code: "child_code")

        expect(summary.created).to eq(%w[root_code child_code])
        expect(root).to be_root
        expect(root.description).to eq("desc")
        expect(root.tag_list).to eq("a, b")
        expect(child.parent_id).to eq(root.id)
      end

      it "skips creating a category whose code already exists, leaving it untouched" do
        existing = create(:category, code: "root_code", name: "Existing")
        write_category_yml("001_test", { "categories" => [{ "code" => "root_code", "name" => "New name" }] })

        summary = run("001_test")

        expect(summary.created).to eq([])
        expect(summary.skipped_create).to eq(["root_code"])
        expect(existing.reload.name).to eq("Existing")
      end

      it "attaches image/audio files found alongside category.yml in the same version folder" do
        write_asset("001_test", "pic.png")
        write_asset("001_test", "sound.mp3")
        write_category_yml("001_test", {
          "categories" => [{ "code" => "root_code", "name" => "Root", "image" => "pic.png", "audio" => "sound.mp3" }]
        })

        run("001_test")

        category = Category.find_by!(code: "root_code")
        expect(category[:image]).to be_present
        expect(category[:audio]).to be_present
      end

      it "leaves image/audio blank and warns, without failing, when the file isn't found" do
        write_category_yml("001_test", { "categories" => [{ "code" => "root_code", "name" => "Root", "image" => "missing.png" }] })

        expect { run("001_test") }.to output(/not found/).to_stdout

        expect(Category.find_by!(code: "root_code")[:image]).to be_blank
      end

      it "backfills a still-missing image/audio on a rerun, once the file shows up" do
        write_category_yml("001_test", {
          "categories" => [{ "code" => "root_code", "name" => "Root", "image" => "pic.png", "audio" => "sound.mp3" }]
        })

        first_run = run("001_test")
        expect(first_run.created).to eq(["root_code"])
        expect(Category.find_by!(code: "root_code")[:image]).to be_blank

        write_asset("001_test", "pic.png")

        second_run = run("001_test")

        category = Category.find_by!(code: "root_code")
        expect(second_run.created).to eq([])
        expect(second_run.skipped_create).to eq(["root_code"])
        expect(second_run.attached).to eq(["root_code"])
        expect(category[:image]).to be_present
        expect(category[:audio]).to be_blank # still never provided
      end

      it "leaves an already-attached file alone on a rerun" do
        write_asset("001_test", "pic.png")
        write_category_yml("001_test", { "categories" => [{ "code" => "root_code", "name" => "Root", "image" => "pic.png" }] })

        run("001_test")
        original_image = Category.find_by!(code: "root_code")[:image]

        second_run = run("001_test")

        expect(second_run.attached).to eq([])
        expect(Category.find_by!(code: "root_code")[:image]).to eq(original_image)
      end
    end

    context "moving existing categories" do
      it "reparents a category matched by code" do
        create(:category, code: "old_parent")
        new_parent = create(:category, code: "new_parent")
        moved = create(:category, code: "moved_code", parent: Category.find_by(code: "old_parent"))

        write_category_yml("001_test", { "moves" => { "moved_code" => "new_parent" } })

        summary = run("001_test")

        expect(summary.moved).to eq(["moved_code"])
        expect(moved.reload.parent_id).to eq(new_parent.id)
      end

      it "skips a move when the category is already correctly parented" do
        new_parent = create(:category, code: "new_parent")
        create(:category, code: "moved_code", parent: new_parent)

        write_category_yml("001_test", { "moves" => { "moved_code" => "new_parent" } })

        summary = run("001_test")

        expect(summary.moved).to eq([])
        expect(summary.skipped_move).to eq(["moved_code"])
      end

      it "raises instead of silently failing when a referenced code doesn't exist" do
        write_category_yml("001_test", { "moves" => { "missing_code" => "also_missing" } })

        expect { run("001_test") }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "reordering siblings to match the file" do
      it "keeps the declared order even when some were already (mis)parented by an earlier run" do
        parent = create(:category, code: "parent_code")
        # Simulate an earlier run: b and c already moved, in the "wrong" order.
        create(:category, code: "c", parent:)
        create(:category, code: "b", parent:)
        create(:category, code: "a", parent: create(:category, code: "elsewhere"))

        write_category_yml("001_test", {
          "moves" => { "a" => "parent_code", "b" => "parent_code", "c" => "parent_code" }
        })

        summary = run("001_test")

        expect(parent.children.order(:lft).pluck(:code)).to eq(%w[a b c])
        expect(summary.reordered).to include("b", "c")
      end
    end

    context "positioning a new root" do
      it "moves the new root right after the anchor category when root_position is given" do
        create(:category, code: "anchor_code")
        create(:category, code: "far_root")

        write_category_yml("001_test", {
          "categories" => [{ "code" => "new_root", "name" => "New root" }],
          "root_position" => { "code" => "new_root", "after_code" => "anchor_code" }
        })

        run("001_test")

        roots = Category.roots.order(:lft).pluck(:code)
        expect(roots.index("new_root")).to eq(roots.index("anchor_code") + 1)
      end

      it "does nothing when root_position is omitted" do
        write_category_yml("001_test", { "categories" => [{ "code" => "new_root", "name" => "New root" }] })

        expect { run("001_test") }.not_to raise_error
      end
    end
  end
end
