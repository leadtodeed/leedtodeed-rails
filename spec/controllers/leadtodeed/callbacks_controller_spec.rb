# frozen_string_literal: true

require "spec_helper"

RSpec.describe Leadtodeed::CallbacksController, type: :request do
  let(:secret) { "shared-tenant-secret" }
  let(:audience) { "homey.leadtodeed.ai" }
  let(:meeting_id) { "0198f3a0-7c1e-7d2a-9f3b-2a4c6e8d0b12" }
  let(:call_id) { "0198f4b1-7c1e-7d2a-9f3b-2a4c6e8d0b13" }

  let(:payload) do
    {
      "id" => "evt-1",
      "type" => "meeting.completed",
      "occurred_at" => "2026-08-20T14:03:12Z",
      "data" => {
        "meeting_id" => meeting_id,
        "call_id" => call_id,
        "status" => "completed",
        "metadata" => { "referral_slug" => "sa-acme-0001" }
      }
    }
  end

  def token(aud: audience, key: secret)
    now = Time.now.to_i
    JWT.encode({ aud: aud, sub: "", iat: now, exp: now + 300 }, key, "HS256")
  end

  def post_callback(body: payload, auth: "Bearer #{token}")
    post "/api/leadtodeed/callbacks",
         params: body.to_json,
         headers: { "Content-Type" => "application/json", "Authorization" => auth }
  end

  before do
    Leadtodeed::Callbacks.reset!
    Rails.cache.clear
    Leadtodeed::Rails.config.jwt_secret = secret
    Leadtodeed::Rails.config.backend_url = "https://#{audience}"
    Rails.application.routes.draw do
      mount Leadtodeed::Rails::Engine => "/api/leadtodeed"
    end
  end

  after do
    Leadtodeed::Callbacks.reset!
    Leadtodeed::Rails.config.jwt_secret = nil
    Leadtodeed::Rails.config.backend_url = nil
    Rails.application.reload_routes!
  end

  it "dispatches a verified callback to its subscriber" do
    received = []
    Leadtodeed.callbacks { |e| e.subscribe("meeting.completed") { |ev| received << ev } }

    post_callback

    expect(response).to have_http_status(:ok)
    expect(received.size).to eq(1)
    expect(received.first.meeting_id).to eq(meeting_id)
    # The call id is what keys the recording and the transcript, so a
    # handler needs it to join either back to the booking.
    expect(received.first.call_id).to eq(call_id)
    expect(received.first.status).to eq("completed")
    # The tenant's own domain rides in metadata — the platform stores it
    # verbatim and never reads it.
    expect(received.first.metadata["referral_slug"]).to eq("sa-acme-0001")
  end

  it "also feeds subscribers registered for everything" do
    seen = []
    Leadtodeed.callbacks do |e|
      e.subscribe("meeting.completed") { |ev| seen << [:typed, ev.type] }
      e.all { |ev| seen << [:all, ev.type] }
    end

    post_callback

    expect(seen).to contain_exactly([:typed, "meeting.completed"], [:all, "meeting.completed"])
  end

  it "rejects a callback with no token" do
    post_callback(auth: "")
    expect(response).to have_http_status(:unauthorized)
  end

  it "rejects a token signed with the wrong secret" do
    post_callback(auth: "Bearer #{token(key: "not-our-secret")}")
    expect(response).to have_http_status(:unauthorized)
  end

  # The audience IS the tenant. A token minted for another tenant must not
  # be able to inject events into this one.
  it "rejects a token minted for another tenant" do
    post_callback(auth: "Bearer #{token(aud: "someone-else.leadtodeed.ai")}")
    expect(response).to have_http_status(:unauthorized)
  end

  # New event types ship on the platform before every app has a handler.
  # Answering anything but 2xx would make the platform retry an event
  # nobody is ever going to want.
  it "accepts and ignores an unknown type" do
    post_callback(body: payload.merge("type" => "meeting.something_new"))
    expect(response).to have_http_status(:ok)
  end

  it "delivers a repeated event id only once" do
    count = 0
    Leadtodeed.callbacks { |e| e.subscribe("meeting.completed") { count += 1 } }

    post_callback
    post_callback

    expect(response).to have_http_status(:ok)
    expect(count).to eq(1), "at-least-once delivery must not become at-least-twice processing"
  end

  # A handler that raises has to reach the platform as a 5xx, or the event is
  # marked delivered and silently lost. Asserted on the STATUS rather than on
  # the exception: 5xx is what the platform actually sees and branches on.
  it "answers 5xx when a handler raises so the platform retries" do
    Leadtodeed.callbacks { |e| e.subscribe("meeting.completed") { raise "handler exploded" } }

    post_callback

    expect(response.status).to be >= 500
  end

  # And the dedupe claim must be released on the way out — otherwise the
  # retry is greeted by "already handled", answers 200, and the handler
  # never runs. The failure would leave no trace at all.
  it "releases the dedupe claim when a handler raises, so the retry runs" do
    attempts = 0
    Leadtodeed.callbacks do |e|
      e.subscribe("meeting.completed") do
        attempts += 1
        raise "transient" if attempts == 1
      end
    end

    post_callback
    expect(response.status).to be >= 500

    post_callback

    expect(response).to have_http_status(:ok)
    expect(attempts).to eq(2), "the retry was swallowed by a stale dedupe claim"
  end

  it "rejects a malformed body without dispatching" do
    post "/api/leadtodeed/callbacks",
         params: "not json",
         headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{token}" }

    expect(response).to have_http_status(:bad_request)
  end

  it "exposes fail_reason on a failed meeting" do
    reason = nil
    Leadtodeed.callbacks { |e| e.subscribe("meeting.failed") { |ev| reason = ev.fail_reason } }

    post_callback(body: {
                    "id" => "evt-2", "type" => "meeting.failed",
                    "occurred_at" => "2026-08-20T14:00:45Z",
                    "data" => { "meeting_id" => meeting_id, "status" => "failed",
                                "fail_reason" => "agent_no_answer" }
                  })

    expect(reason).to eq("agent_no_answer")
  end
end
