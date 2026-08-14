# frozen_string_literal: true

module Leadtodeed
  # Receives platform callbacks: POST /api/leadtodeed/callbacks
  #
  # This exists so no host app hand-rolls it. The three things that decide
  # whether a callback is delivered exactly once are all here — signature
  # verification, dedupe, and which status code means "retry" — and each of
  # them is easy to get wrong in a way nothing notices for months.
  class CallbacksController < ApplicationController
    # Server-to-server: no session, no CSRF token, no user.
    skip_before_action :verify_authenticity_token, raise: false
    skip_before_action :authenticate_user!, raise: false

    # How long a delivered event id is remembered. Comfortably longer than
    # the platform's retry window; the cache is a best-effort optimisation,
    # not the guarantee. At-least-once is the contract, so handlers must be
    # idempotent regardless of whether this cache still holds the key.
    DEDUPE_TTL = 24 * 60 * 60

    def create
      return head :unauthorized unless verified?

      payload = parse_payload
      return head :bad_request unless payload.is_a?(Hash) && payload["type"]

      event = Callbacks::Event.new(payload)
      return head :ok if duplicate?(event)

      Callbacks.dispatch(event)
      head :ok
    rescue StandardError => e
      # 5xx so the platform retries. Release the dedupe claim first, or the
      # retry is greeted by "already handled" and the event is lost for good
      # — the failure would be invisible: a 200, a clean log, and a handler
      # that never ran.
      release(event&.id)
      ::Rails.logger.error("[leadtodeed] callback #{event&.id} (#{event&.type}) failed: #{e.class}: #{e.message}")
      raise
    end

    private

    # HS256 with the shared tenant secret, `aud` matching this tenant's own
    # host. Same secret as the outbound direction — one per tenant, used
    # both ways.
    def verified?
      header = request.headers["Authorization"].to_s
      return false unless header.start_with?("Bearer ")

      secret = Leadtodeed::Rails.config.jwt_secret
      return false if secret.blank?

      JWT.decode(header.delete_prefix("Bearer "), secret, true, **jwt_options)
      true
    rescue JWT::DecodeError => e
      ::Rails.logger.warn("[leadtodeed] callback rejected: #{e.class}: #{e.message}")
      false
    end

    def jwt_options
      audience = Leadtodeed::Rails.config.audience
      return { algorithm: "HS256" } if audience.blank?

      { algorithm: "HS256", aud: audience, verify_aud: true }
    end

    def parse_payload
      request.body.rewind
      JSON.parse(request.body.read)
    rescue JSON::ParserError
      nil
    end

    # A duplicate answers 200, not 409: a repeat is the platform doing
    # exactly what at-least-once delivery promises, not an error.
    def duplicate?(event)
      return false if event.id.blank?
      return false if claim(event.id)

      ::Rails.logger.info("[leadtodeed] duplicate callback #{event.id} (#{event.type}) ignored")
      true
    end

    # True when this process is the first to see the id.
    def claim(event_id)
      ::Rails.cache.write(cache_key(event_id), true, expires_in: DEDUPE_TTL, unless_exist: true)
    end

    def release(event_id)
      return if event_id.blank?

      ::Rails.cache.delete(cache_key(event_id))
    end

    def cache_key(event_id)
      "leadtodeed:callback:#{event_id}"
    end
  end
end
