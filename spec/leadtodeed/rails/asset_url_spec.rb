# frozen_string_literal: true

RSpec.describe Leadtodeed::Rails::AssetUrl do
  describe ".resolve" do
    let(:backend) { "https://tenant.leadtodeed.ai" }

    it "returns nil for nil" do
      expect(described_class.resolve(nil, backend_url: backend)).to be_nil
    end

    it "returns nil for a blank string" do
      expect(described_class.resolve("  ", backend_url: backend)).to be_nil
    end

    it "joins a bare path onto the backend URL" do
      expect(described_class.resolve("/widget/abc123/leadtodeed-widget.js", backend_url: backend))
        .to eq("https://tenant.leadtodeed.ai/widget/abc123/leadtodeed-widget.js")
    end

    it "joins a path without a leading slash onto the backend URL" do
      expect(described_class.resolve("widget/abc123/leadtodeed-widget.js", backend_url: backend))
        .to eq("https://tenant.leadtodeed.ai/widget/abc123/leadtodeed-widget.js")
    end

    it "keeps only the path of an absolute URL, taking the host from the backend URL" do
      expect(described_class.resolve("https://leadtodeed.ai/widget/abc123/leadtodeed-widget.js", backend_url: backend))
        .to eq("https://tenant.leadtodeed.ai/widget/abc123/leadtodeed-widget.js")
    end

    it "tolerates a trailing slash on the backend URL" do
      expect(described_class.resolve("/widget/abc123/leadtodeed-widget.js", backend_url: "#{backend}/"))
        .to eq("https://tenant.leadtodeed.ai/widget/abc123/leadtodeed-widget.js")
    end

    it "returns the value verbatim when the backend URL is missing" do
      url = "https://leadtodeed.ai/widget/abc123/leadtodeed-widget.js"
      expect(described_class.resolve(url, backend_url: nil)).to eq(url)
    end

    it "returns the value verbatim when the backend URL is blank" do
      url = "https://leadtodeed.ai/widget/abc123/leadtodeed-widget.js"
      expect(described_class.resolve(url, backend_url: " ")).to eq(url)
    end

    it "returns the value verbatim when it is not parseable as a URI" do
      expect(described_class.resolve("https://bad url", backend_url: backend)).to eq("https://bad url")
    end

    it "returns the value verbatim when it has no path (bare host URL)" do
      expect(described_class.resolve("https://leadtodeed.ai", backend_url: backend)).to eq("https://leadtodeed.ai")
    end

    it "defaults the backend URL from LEADTODEED_BACKEND_URL" do
      ENV["LEADTODEED_BACKEND_URL"] = backend
      expect(described_class.resolve("/widget/abc123/leadtodeed-widget.js"))
        .to eq("https://tenant.leadtodeed.ai/widget/abc123/leadtodeed-widget.js")
    ensure
      ENV.delete("LEADTODEED_BACKEND_URL")
    end
  end
end
