# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require "jwt"

module Leadtodeed
  class Meetings
    # HTTP + auth for the meetings API.
    #
    # Split from Meetings so that class is just the four endpoints and this
    # one is the part that has to be right: minting the JWT, and turning a
    # non-2xx into the specific error a caller can act on.
    class Transport
      # Two 409s mean different things, and so do two 404s, so the mapping
      # keys on the platform's `error` code wherever the status is ambiguous.
      ERRORS_BY_CODE = {
        "meeting_conflict" => MeetingConflictError,
        "idempotency_key_reuse" => IdempotencyKeyReuseError,
        "not_cancellable" => NotCancellableError,
        "recording_not_ready" => RecordingNotReadyError
      }.freeze

      ERRORS_BY_STATUS = {
        401 => UnauthorizedError,
        404 => NotFoundError,
        422 => ValidationError
      }.freeze

      HTTP_METHODS = {
        get: Net::HTTP::Get,
        post: Net::HTTP::Post,
        delete: Net::HTTP::Delete
      }.freeze

      def initialize(config)
        @config = config
      end

      def base_url
        config.meetings_url or
          raise Error, "no meetings_url configured (set LEADTODEED_MEETINGS_URL or LEADTODEED_BACKEND_URL)"
      end

      # Issues the request and returns the parsed body, raising a typed error
      # for anything that is not 2xx.
      def call(method, path, body: nil, headers: {}, sub: nil)
        response = send_request(method, path, body: body, headers: headers, sub: sub)
        parsed = parse(response.body)
        return parsed if response.is_a?(Net::HTTPSuccess)

        raise_for(response, parsed)
      end

      # Like #call but hands back the raw response, for the one endpoint
      # whose success is a redirect rather than a body.
      def send_request(method, path, body: nil, headers: {}, sub: nil)
        uri = URI.parse("#{base_url}#{path}")
        http(uri).request(build_request(method, uri, body, headers, sub))
      end

      def raise_for(response, parsed = parse(response.body))
        status = response.code.to_i
        code = parsed["error"]
        klass = ERRORS_BY_CODE[code] || ERRORS_BY_STATUS[status] || Error

        raise klass.new(code || "leadtodeed meetings: HTTP #{status}",
                        status: status, body: parsed)
      end

      private

      attr_reader :config

      def build_request(method, uri, body, headers, sub)
        req = HTTP_METHODS.fetch(method).new(uri)
        req["Authorization"] = "Bearer #{token(sub)}"
        req["Accept"] = "application/json"
        headers.each { |name, value| req[name] = value }
        return req unless body

        req["Content-Type"] = "application/json"
        req.body = JSON.generate(body)
        req
      end

      def http(uri)
        Net::HTTP.new(uri.host, uri.port).tap do |h|
          h.use_ssl = uri.scheme == "https"
          h.open_timeout = config.http_timeout
          h.read_timeout = config.http_timeout
        end
      end

      def parse(body)
        return {} if body.nil? || body.empty?

        JSON.parse(body)
      rescue JSON::ParserError
        {}
      end

      # `sub` is the acting user, for the platform's logs. It is NOT how the
      # platform decides anything: meetings are system-created, and the
      # tenant comes from `aud`. Blank is the server-to-server convention.
      def token(sub)
        secret = config.jwt_secret or
          raise Error, "no jwt_secret configured (set LEADTODEED_JWT_SECRET)"
        audience = config.audience or
          raise Error, "no audience configured (set LEADTODEED_BACKEND_URL)"

        now = Time.now.to_i
        claims = { aud: audience, sub: sub.to_s, iat: now, exp: now + 300 }
        JWT.encode(claims, secret, "HS256")
      end
    end
  end
end
