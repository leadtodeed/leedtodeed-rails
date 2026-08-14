# frozen_string_literal: true

module Leadtodeed
  class Meetings
    # Raised for anything the platform refused.
    #
    # Subclasses carry the parts of the response a caller can act on: a bare
    # "422" tells a form nothing, `details` tells it which field to mark; a
    # bare "409" tells a booking screen nothing, `meeting_id` lets it link to
    # the meeting already in the way.
    class Error < StandardError
      attr_reader :status, :body

      def initialize(message, status: nil, body: nil)
        super(message)
        @status = status
        @body = body
      end

      # Machine-readable code from the platform ("meeting_conflict",
      # "recording_not_ready", …). Branch on this rather than on the message.
      def code
        body && body["error"]
      end
    end

    # 422. `details` is [{"field" => "participants[0].phone", "code" => "not_e164"}].
    class ValidationError < Error
      def details
        Array(body && body["details"])
      end
    end

    # 409 meeting_conflict. The fee earner already has a live booking within
    # the conflict window; `meeting_id` names it so the app can link to it
    # rather than telling the user to go and look.
    class MeetingConflictError < Error
      def meeting_id
        body && body["meeting_id"]
      end
    end

    # 409 idempotency_key_reuse — the same key with a different body. A
    # client bug, not a retry.
    class IdempotencyKeyReuseError < Error; end

    # 409 not_cancellable. Once dialling starts the call runs its course.
    class NotCancellableError < Error
      def status_name
        body && body["status"]
      end
    end

    class NotFoundError < Error; end
    class UnauthorizedError < Error; end

    # The meeting exists but its recording has not been published. Should be
    # rare: meeting.completed is deliberately held until the recording is
    # fetchable, so seeing this means the platform gave up waiting for a
    # transcode that never arrived.
    class RecordingNotReadyError < Error; end
  end
end
