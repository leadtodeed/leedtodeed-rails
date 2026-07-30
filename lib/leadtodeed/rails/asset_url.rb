# frozen_string_literal: true

require "uri"

module Leadtodeed
  module Rails
    # Resolves widget asset override URLs against LEADTODEED_BACKEND_URL.
    #
    # LEADTODEED_BACKEND_URL is the source of truth for the host: the
    # per-asset value (LEADTODEED_WIDGET_URL, or a host app's equivalent) may
    # be either an absolute URL or a bare path — only its path is kept and
    # joined onto the backend URL. This makes the asset pins immune to a
    # per-asset value pointing at the wrong host, which the backend-keyed
    # Content-Security-Policy of a host app would block anyway.
    #
    # Without a backend URL the value is returned verbatim (legacy behaviour).
    module AssetUrl
      module_function

      def resolve(value, backend_url: ENV.fetch("LEADTODEED_BACKEND_URL", nil))
        value = value.to_s.strip
        return if value.empty?

        backend = backend_url.to_s.strip
        path = path_of(value)
        return value if backend.empty? || path.nil?

        URI.join(backend, path).to_s
      end

      def path_of(value)
        path = URI.parse(value).path
        path unless path.to_s.empty?
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
