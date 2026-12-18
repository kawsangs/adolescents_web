# frozen_string_literal: true

module CategoryMigrations
  # Generic runner for a category restructuring batch under
  # lib/tasks/data/category_migrations/<version>/. Each version is its own
  # folder containing a category.yml plus any image/audio files it
  # references, e.g.:
  #
  #   lib/tasks/data/category_migrations/202612_child_marriage/
  #     category.yml
  #     child_marriage.png
  #     child_marriage.mp3
  #
  # Add a new folder for the next update rather than editing an old one.
  #
  # category.yml format:
  #   categories:            # new categories to create, parent before child
  #     - code: ...
  #       name: ...
  #       parent_code: ...   # nil/omitted for a new root
  #       description: ...
  #       tag_list: ...
  #       image: ...         # filename only, looked up in the same folder
  #       audio: ...         # filename only, looked up in the same folder
  #   moves:                 # existing categories to reparent: code => new parent code
  #     some_code: new_parent_code
  #   root_position:         # optional: place a new root next to an existing one
  #     code: ...
  #     after_code: ...
  #
  # Safe to re-run: existing codes are skipped on create (other than
  # backfilling a still-missing image/audio - see #backfill_attachments),
  # already-correct parents are skipped on move, and sibling order is
  # always re-asserted to match the file.
  class Migrator
    ROOT_DIR = Rails.root.join("lib", "tasks", "data", "category_migrations")
    DATA_FILENAME = "category.yml"

    Summary = Struct.new(:created, :skipped_create, :attached, :moved, :skipped_move, :reordered) do
      def report
        {
          "Created" => created,
          "Already existed, skipped" => skipped_create,
          "Attached newly available image/audio" => attached,
          "Moved" => moved,
          "Already correctly parented, skipped" => skipped_move,
          "Reordered to match file order" => reordered
        }.each do |label, codes|
          puts "#{label} (#{codes.size}): #{codes.join(', ')}" if codes.any?
        end
        puts "Done."
      end
    end

    def self.call(version, root_dir: ROOT_DIR)
      new(version, root_dir:).call
    end

    def self.available_versions(root_dir: ROOT_DIR)
      Dir.glob(root_dir.join("*", DATA_FILENAME)).map { |path| File.basename(File.dirname(path)) }.sort
    end

    def initialize(version, root_dir:)
      @dir = root_dir.join(version)
      data = YAML.load_file(dir.join(DATA_FILENAME))

      @new_categories = (data["categories"] || []).map(&:symbolize_keys)
      @categories_to_move = data["moves"] || {}
      @root_position = data["root_position"]
      @summary = Summary.new([], [], [], [], [], [])
    end

    def call
      Category.transaction do
        create_categories
        move_categories
        reorder_children
        position_root
      end

      summary
    end

    private
      attr_reader :dir, :new_categories, :categories_to_move, :root_position, :summary

      def create_categories
        new_categories.each do |attrs|
          existing = Category.find_by(code: attrs[:code])

          if existing
            summary.skipped_create << attrs[:code]
            backfill_attachments(existing, attrs)
            next
          end

          create_category(attrs)
          summary.created << attrs[:code]
        end
      end

      def create_category(attrs)
        parent = Category.find_by!(code: attrs[:parent_code]) if attrs[:parent_code]

        category = Category.new(
          code: attrs[:code],
          name: attrs[:name],
          description: attrs[:description],
          tag_list: attrs[:tag_list],
          parent:
        )
        attach_file(category, :image, attrs[:image])
        attach_file(category, :audio, attrs[:audio])
        category.save!
        category
      end

      # For a category that already existed (so #create_category never ran
      # for it): pick up an image/audio that wasn't available on a previous
      # run but has since been added, without touching a file it already has.
      def backfill_attachments(category, attrs)
        image_attached = category[:image].blank? && attach_file(category, :image, attrs[:image])
        audio_attached = category[:audio].blank? && attach_file(category, :audio, attrs[:audio])

        return unless image_attached || audio_attached

        category.save!
        summary.attached << category.code
      end

      # Returns true if a file was actually attached, false otherwise
      # (nothing listed for this column, or the file isn't on disk yet).
      def attach_file(category, column, filename)
        return false if filename.blank?

        path = dir.join(filename)

        unless File.exist?(path)
          puts "  [warn] #{column} not provided for #{category.code} (#{path} not found) - leaving blank"
          return false
        end

        category.public_send("#{column}=", File.open(path))
        true
      end

      def move_categories
        categories_to_move.each do |code, new_parent_code|
          category = Category.find_by!(code:)
          new_parent = Category.find_by!(code: new_parent_code)

          if category.parent_id == new_parent.id
            summary.skipped_move << code
            next
          end

          category.move_to_child_of(new_parent)
          summary.moved << code
        end
      end

      # Desired sibling order per parent, taken straight from the file's
      # order: new categories first (in the order they're listed), then
      # moved ones (in the order `moves` lists them). Keeps reruns stable
      # even when a move above was skipped because the parent was already
      # correct, which on its own would leave that child wherever an
      # earlier run had appended it.
      def desired_order_by_parent
        @desired_order_by_parent ||= Hash.new { |h, k| h[k] = [] }.tap do |order|
          new_categories.each do |attrs|
            order[attrs[:parent_code]] << attrs[:code] if attrs[:parent_code]
          end
          categories_to_move.each do |code, new_parent_code|
            order[new_parent_code] << code
          end
        end
      end

      def reorder_children
        desired_order_by_parent.each_value do |codes|
          next if codes.size < 2

          previous = Category.find_by!(code: codes.first)
          codes[1..].each do |code|
            node = Category.find_by!(code:)
            node.move_to_right_of(previous) # safe/idempotent if already in that spot
            summary.reordered << code
            previous = node
          end
        end
      end

      def position_root
        return if root_position.blank?

        root = Category.find_by(code: root_position["code"])
        return unless root&.root?

        anchor = Category.find_by!(code: root_position["after_code"])
        root.move_to_right_of(anchor)
      end
  end
end
