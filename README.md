# Leadtodeed Rails

Drop-in Rails engine that adds browser-based phone calls (WebRTC) to your app. Users can make and receive calls right from the browser — no plugins, no downloads.

## Requirements

- Ruby >= 3.2, Rails >= 7.0
- [importmap-rails](https://github.com/rails/importmap-rails) + [Stimulus](https://stimulus.hotwired.dev/)
- An auth system with `current_user` and `authenticate_user!` (e.g. [Devise](https://github.com/heartcombo/devise))

## Setup

Add the gem and bundle:

```ruby
gem "leadtodeed-rails"
```

Set the environment variables:

- `LEADTODEED_JWT_SECRET` — secret for signing JWT tokens
- `LEADTODEED_BACKEND_URL` — your backend URL (e.g. `https://your-tenant.leadtodeed.ai`). Source of truth for the backend host: widget asset overrides are resolved against it.
- `LEADTODEED_WIDGET_URL` — optional override for the bundled widget JS. Accepts a path (`/widget/{hash}/leadtodeed-widget.js`) or an absolute URL — either way only the path is kept and joined onto `LEADTODEED_BACKEND_URL` (without a backend URL the value is used verbatim).
- `LEADTODEED_PRIMARY_COLOR` — widget accent color, hex (optional, defaults to `#8B5CF6`)

### Canary rollout

Roll a new widget build out to specific people before everyone else:

- `LEADTODEED_WIDGET_URL_CANARY` — the new widget JS (same path/URL semantics as `LEADTODEED_WIDGET_URL`; falls back to it when unset)
- `LEADTODEED_CANARY_SUBS` — comma-separated principals to receive the canary, in JWT `sub` format (whatever your `#leadtodeed_attributes` returns, e.g. `123,staff_45`)

Canary principals are served a second importmap with the canary pins. Pass it in your layout:

```slim
= javascript_importmap_tags "application", importmap: leadtodeed_importmap
```

Host apps that pin their own leadtodeed assets can join the scheme by reading the env var through `Leadtodeed::Rails::Canary.env("MY_ASSET_URL")` in their `config/importmap.rb` — the `_CANARY` sibling wins while the canary map is drawn.

Mount the engine in `config/routes.rb`:

```ruby
mount Leadtodeed::Rails::Engine => "/api/leadtodeed"
```

This gives you `POST /api/leadtodeed/token` — returns a short-lived JWT for the current user.

Your `current_user` needs to respond to `email`, `id`, and `name`.

## Usage

Render the widget in your layout:

```slim
body
  = render "leadtodeed/widget"
```

That's it. The widget only shows for signed-in users. Any `<a href="tel:...">` link is automatically intercepted and routed through WebRTC.

### JavaScript API

```javascript
window.leadtodeedCall("+15551234567")

// or directly
window.leadtodeedPhone.call("+15551234567")
window.leadtodeedPhone.answer()
window.leadtodeedPhone.reject()
window.leadtodeedPhone.hangup()
```

### Caller info link

You can show a clickable link in the call popup (e.g. to a CRM record) by defining `window.leadtodeedOnCall`. The widget calls it on incoming calls with the phone number and a `done` callback:

```javascript
window.leadtodeedOnCall = async (phone, done) => {
  try {
    const resp = await fetch(`/clients/search?phone=${encodeURIComponent(phone)}`, {
      credentials: "same-origin",
      headers: { Accept: "application/json" },
    })
    if (!resp.ok) return done(null)
    const data = await resp.json()
    done({ link: data.link, text: data.display_name })
  } catch (e) {
    done(null)
  }
}
```

Pass `{ link, text }` to show a link, or `null` to skip. To wire it up, override the widget partial:

```slim
= leadtodeed_widget_tag
- if user_signed_in?
  div data-controller="leadtodeed leadtodeed-call" style="display:contents"

  javascript:
    window.leadtodeedOnCall = async (phone, done) => {
      try {
        const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content
        const resp = await fetch(`/clients/search?phone=${encodeURIComponent(phone)}`, {
          credentials: 'same-origin',
          headers: { 'X-CSRF-Token': csrfToken, 'Accept': 'application/json' }
        })
        if (!resp.ok) return done(null)
        const data = await resp.json()
        done({ link: data.link, text: data.display_name })
      } catch(e) { done(null) }
    }
```

## Scheduled calls (meetings)

Book a call and the platform rings the fee earner at that time, dials the
other parties, bridges everyone, and records it.

```ruby
meeting_id = Leadtodeed.meetings.create(
  start_time: 2.hours.from_now,
  participants: [
    # Dial order. The first is rung first and alone, and hears the
    # announcement before anyone else is dialled.
    { id: fee_earner.id.to_s,
      consent_to_be_called_given_at: fee_earner.created_at },
    { id: client.id.to_s,
      phone: client.phone,                  # strict E.164, leading +
      name: client.full_name,
      consent_to_be_called_given_at: client.consent_given_at }
  ],
  metadata: { "referral_slug" => referral.slug },
  idempotency_key: "referral-#{referral.id}-#{params[:click_token]}"
)
```

**There is no privileged participant.** The first is simply the one rung
first — not necessarily staff, not necessarily a user of your app, not
necessarily whoever asked for the call.

**How someone is reached is derived.** If `id` resolves to an extension on the
platform, that is dialled; otherwise `phone` is. One of the two is required
and both may be given. A participant can be a bare number belonging to
someone with no account anywhere.

`consent_to_be_called_given_at` is required for **every** participant and must
be in the past. Source it from a stored consent record — never `Time.current`
in the form, which records that the form was submitted, not that anyone
consented.

### Two ids

`create` returns the **meeting id** — the booking. A booking produces one
call, or two when the first goes unanswered and the platform retries once.
The **call id** is what keys the recording and the transcript; it arrives in
the callbacks and is listed by `get(id)`.

Errors are typed, so a controller can respond to each properly:

```ruby
rescue Leadtodeed::Meetings::ValidationError => e
  e.details            # [{"field" => "participants[0].phone", "code" => "not_e164"}]
rescue Leadtodeed::Meetings::MeetingConflictError => e
  e.meeting_id         # the booking already in the way — link to it
rescue Leadtodeed::Meetings::NotCancellableError => e
  e.status_name        # "running" — the call started; it runs its course
```

Also `.get(id)`, `.cancel(id)`, `.recording_url(meeting_id, call_id)` (stable,
needs the auth header) and `.recording_location(meeting_id, call_id)` (follows
the redirect and returns the short-lived presigned URL). Both take a call id
because a retried booking has two recordings.

### Callbacks

The engine mounts `POST /api/leadtodeed/callbacks`. It verifies the platform's
JWT, dedupes on the event id, and dispatches — so a host app writes handlers
and nothing else:

```ruby
# config/initializers/leadtodeed.rb
Leadtodeed.callbacks do |events|
  events.subscribe "meeting.completed" do |event|
    # event.meeting_id is the booking; event.call_id is the attempt, and
    # what the recording and transcript are keyed on.
    Referral.find_by(slug: event.metadata["referral_slug"])
            &.record_call!(event.meeting_id, event.call_id)
  end

  events.subscribe "meeting.failed" do |event|
    Notifier.call_failed(event.meeting_id, event.fail_reason)
  end

  events.all AuditLogger.new    # blocks or anything responding to #call
end
```

Types: `meeting.running`, `meeting.completed`, `meeting.failed`,
`meeting.cancelled`.

**`meeting.completed` means the recording is fetchable**, not just that the
call ended — the platform holds it until both are true, so a handler can go
straight for the recording without racing the transcode.

**A retried attempt produces no callback.** A no-answer is retried once, about
five minutes later, and the booking stays running in between. You hear
`meeting.failed` once, after the retry is used up — not for each attempt.

Rules the engine enforces so you don't have to:

- an unknown `type` gets a 2xx and is ignored, so the platform can ship new
  event types before your app knows about them;
- a handler that raises produces a 5xx, so the platform retries;
- delivery is at-least-once, so **handlers must be idempotent** — the dedupe
  cache is an optimisation, not a guarantee.

Configuration defaults from the env vars you already set for the widget
(`LEADTODEED_JWT_SECRET`, `LEADTODEED_BACKEND_URL`). Override in an
initializer if needed:

```ruby
Leadtodeed::Rails.configure do |c|
  c.meetings_url = "https://homey.leadtodeed.ai/meetings"
end
```

## Development

```bash
bundle exec rake        # specs + RuboCop
bundle exec rspec       # specs only
bundle exec rubocop     # lint only
```

## How it works

```mermaid
graph TD
    A[Your Rails App] -->|renders widget| B[Browser]
    A -->|POST /api/leadtodeed/token| B
    B -->|JWT auth| C[Leadtodeed Backend]
    B <-->|WebSocket + WebRTC| C
```
