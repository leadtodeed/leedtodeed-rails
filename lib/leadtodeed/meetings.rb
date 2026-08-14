# frozen_string_literal: true

require "net/http"
require "securerandom"

require_relative "meetings/errors"
require_relative "meetings/transport"

module Leadtodeed
  # Client for the platform's scheduled-call API.
  #
  # Deliberately tiny and hand-written against api/openapi.yaml rather than
  # generated: four endpoints do not justify a Ruby codegen toolchain, and the
  # part worth centralising is not the request shapes — it is the auth, which
  # lives in Meetings::Transport.
  #
  #   Leadtodeed.meetings.create(
  #     start_time: 2.hours.from_now,
  #     participants: [
  #       { id: fee_earner.id.to_s,
  #         consent_to_be_called_given_at: fee_earner.created_at },
  #       { id: client.id.to_s, phone: client.phone,
  #         consent_to_be_called_given_at: client.consent_given_at }
  #     ],
  #     metadata: { "referral_slug" => referral.slug }
  #   ) # => "0198f3a0-…"
  #
  # Participants are in DIAL ORDER: the first is rung first and alone, and
  # hears the announcement before anyone else is dialled. There is no
  # privileged party beyond that — the first leg need not be staff, need not
  # be a user of your app, and need not be whoever asked for the call.
  #
  # Every host app that talks to the platform goes through this, so a JWT is
  # minted correctly once instead of being re-derived (and eventually
  # mis-derived) per app.
  class Meetings
    def initialize(config: Leadtodeed::Rails.config, transport: nil)
      @transport = transport || Transport.new(config)
    end

    # Books a call. Returns the MEETING id (String) — the booking.
    #
    # That is not the call id. A booking produces one call in the ordinary
    # case and two when the first goes unanswered and is retried, and it is
    # the CALL id that keys the recording and the transcript. Call ids arrive
    # in the callbacks, and `get(id)` lists them.
    #
    # `idempotency_key` should be stable per user action (per click), not per
    # attempt: that is what makes a double-submit safe. One is generated when
    # omitted, which protects against a retry inside this method but not
    # against the user clicking twice.
    def create(start_time:, participants:, metadata: nil,
               idempotency_key: SecureRandom.uuid, sub: nil)
      body = {
        start_time: iso8601(start_time),
        participants: participants.map { |participant| participant_params(participant) }
      }
      body[:metadata] = metadata.transform_values(&:to_s) if metadata && !metadata.empty?

      transport.call(:post, "/api/v1/meetings", body: body, sub: sub,
                                                headers: { "Idempotency-Key" => idempotency_key })["id"]
    end

    # Current state: {"id", "status", "start_time", "created_at", "updated_at"}.
    # Deliberately minimal — the platform echoes nothing back that the app
    # already knows.
    def get(id, sub: nil)
      transport.call(:get, "/api/v1/meetings/#{id}", sub: sub)
    end

    # Cancels a booking that has not started dialling. Idempotent: cancelling
    # an already-cancelled meeting succeeds.
    def cancel(id, sub: nil)
      transport.call(:delete, "/api/v1/meetings/#{id}", sub: sub)
    end

    # The URL of a CALL's recording endpoint. Stable and safe to store, unlike
    # the presigned URL it redirects to, which expires in minutes.
    #
    # Per call, not per meeting: a booking that was retried has two calls, and
    # "the recording of the meeting" would be a question with two answers. The
    # call id comes from the meeting.completed callback, or from `get(id)`.
    #
    # It needs an Authorization header, so this is for server-side fetches or
    # a proxy action in the host app — not for putting straight in an href.
    def recording_url(meeting_id, call_id)
      "#{transport.base_url}/api/v1/meetings/#{meeting_id}/calls/#{call_id}/recording"
    end

    # Follows the redirect server-side and returns the presigned URL, for
    # when the app wants to hand a browser a link it can actually click.
    #
    # Raises RecordingNotReadyError if the recording never landed — rare,
    # because meeting.completed is held until it exists.
    def recording_location(meeting_id, call_id, sub: nil)
      response = transport.send_request(
        :get, "/api/v1/meetings/#{meeting_id}/calls/#{call_id}/recording", sub: sub
      )
      return response["location"] if response.is_a?(Net::HTTPRedirection)

      # A 404 here is two different facts — no such meeting, or the recording
      # has not landed — told apart by the platform's error code.
      transport.raise_for(response)
    end

    private

    attr_reader :transport

    # `id` and `phone` are each optional but one is required — how someone is
    # reached is derived by the platform, which dials the extension an id
    # resolves to and falls back to the number. Consent is required for
    # everyone, with no exceptions.
    def participant_params(participant)
      attrs = participant.transform_keys(&:to_sym)
      raise ArgumentError, "participant needs an id or a phone" if attrs[:id].nil? && attrs[:phone].nil?

      out = {
        consent_to_be_called_given_at: iso8601(attrs.fetch(:consent_to_be_called_given_at))
      }
      %i[id phone name].each { |key| out[key] = attrs[key].to_s if attrs[key] }
      out
    end

    def iso8601(time)
      return time if time.is_a?(String)

      time.utc.iso8601
    end
  end

  def self.meetings
    @meetings ||= Meetings.new
  end
end
