# frozen_string_literal: true

module Leadtodeed
  module Rails
    # Where the platform is and how we authenticate to it.
    #
    # Everything defaults from the env vars a host app already sets for the
    # widget, so wiring up meetings needs no new configuration in the common
    # case. An initializer can override any of it.
    class Config
      attr_writer :jwt_secret, :backend_url, :meetings_url, :http_timeout

      # Shared HS256 secret. The SAME one that verifies platform requests
      # coming the other way — there is one secret per tenant, used in both
      # directions, and introducing a second would mean two things to rotate.
      def jwt_secret
        @jwt_secret ||= ENV.fetch("LEADTODEED_JWT_SECRET", nil)
      end

      # e.g. "https://homey.leadtodeed.ai"
      def backend_url
        @backend_url ||= ENV.fetch("LEADTODEED_BACKEND_URL", nil)
      end

      # Base URL for the meetings API. The platform is reached through the
      # tenant's own host under a /meetings prefix — never through
      # meetings.leadtodeed.ai, which is an implementation detail and is not
      # what the tenant's CSP or firewall rules know about.
      def meetings_url
        @meetings_url ||= ENV.fetch("LEADTODEED_MEETINGS_URL") do
          backend_url && "#{backend_url.chomp("/")}/meetings"
        end
      end

      # JWT `aud`. The platform derives the tenant from this claim and from
      # nothing else — no request body carries a tenant — so it has to match
      # the tenant's own host exactly.
      def audience
        backend_url&.sub(%r{\Ahttps?://}, "")
      end

      def http_timeout
        @http_timeout ||= 10
      end
    end

    def self.config
      @config ||= Config.new
    end

    def self.configure
      yield config
    end
  end
end
