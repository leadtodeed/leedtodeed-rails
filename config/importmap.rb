# frozen_string_literal: true

# LEADTODEED_WIDGET_URL overrides the vendored asset with an external build.
# It may be an absolute URL or a bare path (e.g. /widget/{hash}/leadtodeed-widget.js);
# either way only its path is used — the host comes from LEADTODEED_BACKEND_URL,
# the source of truth for where the Leadtodeed backend (and its CDN) lives. See
# Leadtodeed::Rails::AssetUrl. Read at app boot so the host's main importmap
# renders the right URL — inline override scripts after javascript_importmap_tags
# don't take effect because the browser has already resolved the import map.
override_url = Leadtodeed::Rails::AssetUrl.resolve(ENV.fetch("LEADTODEED_WIDGET_URL", nil))
if override_url
  pin "leadtodeed-widget", to: override_url, preload: false
else
  pin "leadtodeed-widget", to: "leadtodeed-widget.js", preload: false
end
