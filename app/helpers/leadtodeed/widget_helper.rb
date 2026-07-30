# frozen_string_literal: true

module Leadtodeed
  module WidgetHelper
    # Renders the widget script tag for signed-in users.
    #
    # The widget is loaded via the host app's importmap. The "leadtodeed-widget"
    # pin is set in the gem's config/importmap.rb at boot — by default it points
    # at the vendored asset, but if ENV["LEADTODEED_WIDGET_URL"] is set, the pin
    # is replaced with that path resolved against ENV["LEADTODEED_BACKEND_URL"]
    # (e.g. /widget/{hash}/leadtodeed-widget.js on https://tenant.leadtodeed.ai —
    # see Leadtodeed::Rails::AssetUrl). The override must happen at boot because
    # importmap rendering precedes any module imports — late inline scripts
    # won't take effect.
    def leadtodeed_widget_tag
      return unless user_signed_in?

      javascript_import_module_tag("leadtodeed-widget")
    end
  end
end
