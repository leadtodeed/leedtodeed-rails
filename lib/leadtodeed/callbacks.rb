# frozen_string_literal: true

module Leadtodeed
  # Platform → tenant callbacks, in the shape stripe_event made familiar.
  #
  #   # config/initializers/leadtodeed.rb
  #   Leadtodeed.callbacks do |events|
  #     events.subscribe "meeting.completed" do |event|
  #       ReferralEvent.record!(event.data["meeting_id"], event.data["metadata"])
  #     end
  #     events.all AuditLogger.new    # a block, or anything responding to #call
  #   end
  #
  # The engine owns the parts every app would otherwise get subtly wrong:
  # verifying the JWT, dedupe, and the response codes that decide whether the
  # platform retries. Apps write handlers.
  module Callbacks
    class << self
      # Registered subscribers: type (or :all) => [callable, ...].
      def registry
        @registry ||= Hash.new { |h, k| h[k] = [] }
      end

      def subscribe(type, callable = nil, &block)
        registry[type.to_s] << (callable || block)
      end

      def all(callable = nil, &block)
        registry[:all] << (callable || block)
      end

      def reset!
        @registry = nil
      end

      # Dispatches one event to its subscribers.
      #
      # An unknown type is NOT an error: new event types ship on the platform
      # side before every app has a handler, and answering anything but 2xx
      # would make the platform retry an event nobody is ever going to want.
      #
      # A handler that raises propagates, deliberately — the controller turns
      # it into a 5xx so the platform retries. Swallowing it here would mean
      # a broken handler silently drops events with a cheerful 200.
      def dispatch(event)
        (registry[event.type] + registry[:all]).each { |h| h.call(event) }
        nil
      end
    end

    # One callback, wrapped so handlers read `event.type` rather than
    # digging through a hash.
    class Event
      attr_reader :id, :type, :occurred_at, :data

      def initialize(payload)
        @id = payload["id"]
        @type = payload["type"]
        @occurred_at = payload["occurred_at"]
        @data = payload["data"] || {}
      end

      # The BOOKING.
      def meeting_id
        data["meeting_id"]
      end

      # The ATTEMPT this is about — the id that keys the recording and the
      # transcript. Absent when the booking failed before any call existed
      # (a missed window, or an originate refused outright).
      def call_id
        data["call_id"]
      end

      def status
        data["status"]
      end

      # Tenant-private map, echoed back exactly as it was supplied at
      # booking. The platform never reads it — it is how an app carries its
      # own domain (a referral slug, a source page) across a system that
      # deliberately knows nothing about that domain.
      def metadata
        data["metadata"] || {}
      end

      # Present only on meeting.failed.
      def fail_reason
        data["fail_reason"]
      end

      def to_h
        { "id" => id, "type" => type, "occurred_at" => occurred_at, "data" => data }
      end
    end
  end

  # Registration entry point. See Callbacks above.
  def self.callbacks
    yield Callbacks if block_given?
    Callbacks
  end
end
