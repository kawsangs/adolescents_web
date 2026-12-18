require "rails_helper"

RSpec.describe "Categories", type: :request do
  let(:user) { create(:user) }

  before { sign_in user }

  describe "GET /categories.json" do
    let!(:root) { create(:category, code: "root_code", name: "Root") }
    let!(:child) { create(:category, code: "child_code", name: "Child", parent: root) }

    before { get "/categories.json" }

    it "returns code 200" do
      expect(response).to have_http_status(:ok)
    end

    it "returns pretty-printed (multi-line, indented) JSON" do
      expect(response.body.lines.count).to be > 1
      expect(response.body).to match(/\n\s+"code"/)
    end

    it "returns valid JSON" do
      expect { JSON.parse(response.body) }.not_to raise_error
    end

    it "serializes only root categories, with their attributes and nested children" do
      json_response = JSON.parse(response.body)

      expect(json_response.length).to eq(1)

      root_json = json_response.first
      expect(root_json["code"]).to eq("root_code")
      expect(root_json["name"]).to eq("Root")
      expect(root_json["level"]).to eq(0)
      expect(root_json["children"].length).to eq(1)
      expect(root_json["children"].first["code"]).to eq("child_code")
    end
  end
end
