# frozen_string_literal: true

require "spec_helper"
require "webmock/rspec"

RSpec.describe Leadtodeed::Meetings do
  subject(:client) { described_class.new(config: config) }

  let(:config) do
    Leadtodeed::Rails::Config.new.tap do |c|
      c.jwt_secret = "shared-tenant-secret"
      c.backend_url = "https://homey.leadtodeed.ai"
    end
  end

  let(:base) { "https://homey.leadtodeed.ai/meetings" }
  let(:start_time) { Time.utc(2026, 8, 20, 14, 0, 0) }
  # Dial order: the first is rung first and alone. Reached by extension
  # (an id the platform resolves) and by number respectively.
  let(:participants) do
    [
      { id: "123", consent_to_be_called_given_at: Time.utc(2025, 1, 4, 9, 0, 0) },
      { id: "5501", phone: "+447700900123", name: "Jane Doe",
        consent_to_be_called_given_at: Time.utc(2026, 8, 1, 10, 15, 30) }
    ]
  end
  let(:call_id) { "0198f4b1-7c1e-7d2a-9f3b-2a4c6e8d0b13" }

  def decoded_token(request)
    header = request.headers["Authorization"]
    JWT.decode(header.delete_prefix("Bearer "), "shared-tenant-secret", true,
               algorithm: "HS256", aud: "homey.leadtodeed.ai", verify_aud: true).first
  end

  describe "#create" do
    it "books a meeting and returns its id" do
      stub = stub_request(:post, "#{base}/api/v1/meetings")
             .to_return(status: 201, body: { id: "0198f3a0-7c1e-7d2a-9f3b-2a4c6e8d0b12" }.to_json,
                        headers: { "Content-Type" => "application/json" })

      id = client.create(start_time: start_time,
                         participants: participants,
                         metadata: { "referral_slug" => "sa-acme-0001" },
                         idempotency_key: "click-1")

      expect(id).to eq("0198f3a0-7c1e-7d2a-9f3b-2a4c6e8d0b12")
      expect(stub).to have_been_requested
    end

    # Captured once and asserted on by the two examples below.
    def sent_body
      sent = nil
      stub_request(:post, "#{base}/api/v1/meetings")
        .with { |req| sent = JSON.parse(req.body) }
        .to_return(status: 201, body: { id: "x" }.to_json)
      client.create(start_time: start_time, participants: participants)
      sent
    end

    it "sends RFC3339 UTC times and no caller_user_id" do
      sent = sent_body

      expect(sent).not_to have_key("caller_user_id")
      expect(sent["start_time"]).to eq("2026-08-20T14:00:00Z")
    end

    # The first has no phone — the platform resolves their id to an
    # extension. The second has both.
    it "sends each participant with whatever identifies them" do
      expect(sent_body["participants"]).to eq([
                                                { "id" => "123",
                                                  "consent_to_be_called_given_at" => "2025-01-04T09:00:00Z" },
                                                { "id" => "5501", "phone" => "+447700900123", "name" => "Jane Doe",
                                                  "consent_to_be_called_given_at" => "2026-08-01T10:15:30Z" }
                                              ])
    end

    # The platform derives the tenant from `aud` and nothing else, so a
    # wrong audience is not a cosmetic detail — it is a 401.
    it "signs with the tenant secret and the tenant audience" do
      claims = nil
      stub_request(:post, "#{base}/api/v1/meetings")
        .with { |req| claims = decoded_token(req) }
        .to_return(status: 201, body: { id: "x" }.to_json)

      client.create(start_time: start_time, participants: participants)

      expect(claims["aud"]).to eq("homey.leadtodeed.ai")
      expect(claims["exp"]).to be > claims["iat"]
    end

    it "passes the idempotency key through so a double-submit is safe" do
      stub = stub_request(:post, "#{base}/api/v1/meetings")
             .with(headers: { "Idempotency-Key" => "click-42" })
             .to_return(status: 201, body: { id: "x" }.to_json)

      client.create(start_time: start_time,
                    participants: participants, idempotency_key: "click-42")

      expect(stub).to have_been_requested
    end

    it "raises ValidationError carrying the per-field details" do
      stub_request(:post, "#{base}/api/v1/meetings").to_return(
        status: 422,
        body: { error: "validation_failed",
                details: [{ field: "participants[0].phone", code: "not_e164" }] }.to_json
      )

      expect { client.create(start_time: start_time, participants: participants) }
        .to raise_error(Leadtodeed::Meetings::ValidationError) { |e|
          expect(e.details.first["field"]).to eq("participants[0].phone")
          expect(e.details.first["code"]).to eq("not_e164")
        }
    end

    # The existing meeting is named so the app can link to it rather than
    # telling the user to go and find it.
    it "raises MeetingConflictError naming the existing meeting" do
      stub_request(:post, "#{base}/api/v1/meetings").to_return(
        status: 409,
        body: { error: "meeting_conflict", meeting_id: "0198e1d4-existing" }.to_json
      )

      expect { client.create(start_time: start_time, participants: participants) }
        .to raise_error(Leadtodeed::Meetings::MeetingConflictError) { |e|
          expect(e.meeting_id).to eq("0198e1d4-existing")
        }
    end

    it "distinguishes idempotency-key reuse from a booking conflict" do
      stub_request(:post, "#{base}/api/v1/meetings").to_return(
        status: 409, body: { error: "idempotency_key_reuse" }.to_json
      )

      expect { client.create(start_time: start_time, participants: participants) }
        .to raise_error(Leadtodeed::Meetings::IdempotencyKeyReuseError)
    end
  end

  describe "#get" do
    it "returns the meeting state" do
      stub_request(:get, "#{base}/api/v1/meetings/abc")
        .to_return(status: 200, body: { id: "abc", status: "scheduled" }.to_json)

      expect(client.get("abc")).to include("status" => "scheduled")
    end

    it "raises NotFoundError for an unknown meeting" do
      stub_request(:get, "#{base}/api/v1/meetings/nope")
        .to_return(status: 404, body: { error: "not_found" }.to_json)

      expect { client.get("nope") }.to raise_error(Leadtodeed::Meetings::NotFoundError)
    end
  end

  describe "#cancel" do
    it "cancels a scheduled meeting" do
      stub_request(:delete, "#{base}/api/v1/meetings/abc")
        .to_return(status: 200, body: { id: "abc", status: "cancelled" }.to_json)

      expect(client.cancel("abc")).to include("status" => "cancelled")
    end

    # Once dialling starts the call runs its course; the app needs to say so
    # rather than pretending the cancel worked.
    it "raises NotCancellableError once the call is running" do
      stub_request(:delete, "#{base}/api/v1/meetings/abc")
        .to_return(status: 409, body: { error: "not_cancellable", status: "running" }.to_json)

      expect { client.cancel("abc") }
        .to raise_error(Leadtodeed::Meetings::NotCancellableError) { |e|
          expect(e.status_name).to eq("running")
        }
    end
  end

  describe "#recording_location" do
    it "returns the presigned URL the platform redirects to" do
      stub_request(:get, "#{base}/api/v1/meetings/abc/calls/#{call_id}/recording")
        .to_return(status: 302, headers: { "Location" => "https://s3.example/signed" })

      expect(client.recording_location("abc", call_id)).to eq("https://s3.example/signed")
    end

    # Should be rare: meeting.completed is held until the recording exists,
    # so this means the platform gave up waiting for a transcode.
    it "raises RecordingNotReadyError when the transcode never landed" do
      stub_request(:get, "#{base}/api/v1/meetings/abc/calls/#{call_id}/recording")
        .to_return(status: 404, body: { error: "recording_not_ready" }.to_json)

      expect { client.recording_location("abc", call_id) }
        .to raise_error(Leadtodeed::Meetings::RecordingNotReadyError)
    end
  end

  describe "#recording_url" do
    # Per CALL: a booking that was retried has two, and "the recording of the
    # meeting" would be a question with two answers.
    it "is stable and safe to store, unlike the presigned target" do
      expect(client.recording_url("abc", call_id))
        .to eq("#{base}/api/v1/meetings/abc/calls/#{call_id}/recording")
    end
  end

  describe "participant shape" do
    it "refuses a participant with neither an id nor a phone" do
      req = { consent_to_be_called_given_at: Time.utc(2026, 1, 1) }

      expect { client.create(start_time: start_time, participants: [req]) }
        .to raise_error(ArgumentError, /id or a phone/)
    end
  end

  describe "configuration errors" do
    it "says what is missing rather than sending an unauthenticated request" do
      config.jwt_secret = nil
      stub_request(:post, "#{base}/api/v1/meetings")

      expect { client.create(start_time: start_time, participants: participants) }
        .to raise_error(Leadtodeed::Meetings::Error, /jwt_secret/)
    end

    it "refuses to guess a base URL" do
      config.backend_url = nil
      config.meetings_url = nil

      expect { client.get("abc") }
        .to raise_error(Leadtodeed::Meetings::Error, /meetings_url/)
    end
  end
end
