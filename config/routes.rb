# frozen_string_literal: true

Leadtodeed::Rails::Engine.routes.draw do
  resource :token, only: [:create]

  # Platform → tenant lifecycle callbacks. One endpoint for every kind: the
  # envelope carries a dotted `type`, so a new event type needs a handler in
  # the host app, not a new route here.
  post "callbacks", to: "callbacks#create"
end
