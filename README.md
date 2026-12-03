# ConsentKit

A Roda plugin for EU cookie consent and third-party script management.

ConsentKit registers third-party services by category, gates them on user consent, scopes them per route, builds Content-Security-Policy headers per request, and writes a structured audit trail. It ships a bundled banner + preferences popover (rendered through Roda's `:render` plugin). The whole consent flow works without JavaScript.

## Features

- Category-based consent: necessary, functional, analytics, marketing, social.
- Service registry with per-service scope rules. Load Stripe only on `/checkout`, never on the homepage.
- Per-request CSP header generation that matches the consent state.
- Pluggable audit logger with a stdlib-backed default that writes JSON lines to `$stdout` (captured by systemd journald in production).
- I18n-ready banner and popup preferences partial, bundled in six languages.
- No JavaScript: the banner is rendered by the server, the preferences UI is a native HTML popover, every choice is a plain form POST. Users with scripts blocked can still consent or reject.
- Consent cookie is HttpOnly, nothing reads it client-side.
- Withdrawal route for users to revoke consent at any time.
- Policy versioning that re-prompts users when your policy changes.

## Installation

Add to your Gemfile:

```ruby
gem 'consent_kit'
```

Then in your Roda app:

```ruby
class App < Roda
  plugin :render, escape: true
  plugin :consent_kit
end
```

The plugin pulls in `:render`, `:hash_branches`, and `:cookies` as dependencies. It also adds its bundled views directory to the `:render` plugin's `allowed_paths`, serves the CSS from memory via a hash-branch route, and registers `POST /consent` and `POST /consent/withdraw` via `hash_branch`.

## Configuration

Configuration is process-wide: one registry, one signing key, one policy version per Ruby process. Two Roda apps mounted in the same process share it, so this gem fits one app per process.

Create `config/init/consent_kit.rb` (or wherever your initializers live):

```ruby
ConsentKit.configure do |c|
  c.policy_version = '2026-04-10'
  c.ip_hash_salt   = ENV.fetch('CONSENT_IP_HASH_SALT')
  c.signing_key    = ENV.fetch('CONSENT_SIGNING_KEY')

  c.service :google_analytics,
            category: :analytics,
            url: 'https://www.googletagmanager.com/gtag/js?id=G-XXX',
            contacts: %w[www.googletagmanager.com www.google-analytics.com],
            purpose: 'Site usage analytics',
            privacy_policy: 'https://policies.google.com/privacy'

  c.service :stripe_js,
            category: :necessary,
            url: 'https://js.stripe.com/v3/',
            scope: { paths: ['/checkout/*'] },
            contacts: ['*.stripe.com', '*.stripe.network'],
            purpose: 'Payment processing',
            legal_basis: :contract,
            privacy_policy: 'https://stripe.com/privacy'
end
```

## Signing key and policy version

`signing_key` is required. ConsentKit HMAC-signs the consent cookie so a
tampered value (a user editing categories in DevTools, for example) is
rejected by the server and the banner reappears — which means the audit
trail accurately reflects what the user actually agreed to.

Generate a key once and keep it stable:

```sh
openssl rand -hex 32
```

`policy_version` is embedded in the cookie. When you change which
services or categories you use, bump it:

```ruby
c.policy_version = '2026-05-12'
```

Existing cookies with the previous version are treated as absent on the
next request, so the banner re-prompts every user without any extra
plumbing in your app.

## Usage in views

In your layout:

```erb
<head>
  <link rel="stylesheet" href="/stylesheets/consent_kit.css">
  <%== render_consented_styles %>
</head>
<body>
  <%== yield %>
  <footer>
    <button type="button" popovertarget="consent-preferences">Cookie settings</button>
  </footer>
  <%== render_consent_banner %>
  <%== render_consented_scripts %>
</body>
```

(`<%==` outputs raw HTML under `escape: true`, which consent_kit requires — see Installation.)

`render_consent_banner` is called on every page. It emits the open banner only while no valid consent cookie exists, and always emits the preferences popover, so the footer button above can re-open it after consent has been given. The popover needs a browser from 2024 or later (Popover API); on older browsers the button does nothing, mount your own `GET /consent` page and link to it if that matters.

In a checkout template:

```erb
<%== render_service(:stripe_js) %>
```

In any template that needs to gate content:

```erb
<% if consented?(:social) %>
  <iframe src="https://www.youtube.com/embed/abc"></iframe>
<% else %>
  <div class="placeholder">Click to load video</div>
<% end %>
```

## Gated asset bundles

If you split your CSS/JS into Roda `:assets` bundles for organisation
(`:app`, `:admin`, `:checkout`, …), some bundles may contain code that
only loads after consent — analytics widgets, ad pixels, social embeds.
Map those bundles to a consent category once in configuration, then use
the `consented_assets` helper instead of `assets` in your layout:

```ruby
ConsentKit.configure do |c|
  c.gated_bundles = {
    analytics: %i[ga_widgets admin_analytics],
    marketing: [:fb_pixel]
  }
end
```

```erb
<%== consented_assets(:css, :app)        %>   <%# unconditional %>
<%== consented_assets(:css, :ga_widgets) %>   <%# rendered only when :analytics is consented %>
<%== consented_assets(:js,  :fb_pixel)   %>   <%# rendered only when :marketing is consented %>
```

Bundles not listed under `gated_bundles` render unconditionally —
`:assets` groups remain a general-purpose organisational feature; the
consent gating is layered on top declaratively.

For one-off conditional content that doesn't fit a bundle, use
`consented?` directly:

```erb
<% if consented?(:social) %>
  <iframe src="https://www.youtube.com/embed/abc"></iframe>
<% end %>
```

## Routes mounted by the plugin

- `POST /consent` saves the user's category choices (filtered against the configured `categories` list), sets the signed cookie, and writes an audit record.
- `POST /consent/withdraw` clears the consent and `consent_id` cookies and writes a withdrawal audit record.

Both routes are mounted via `hash_branch('consent')`. They sit inside whatever `route` block your app defines, as long as that block calls `r.hash_branches`. There is no `GET /consent`: the preferences UI is a native popover opened by any `<button type="button" popovertarget="consent-preferences">`; hosts that want a standalone page can mount their own route.

Both POST routes call `check_csrf!` when Roda's `:route_csrf` plugin is loaded, and the bundled forms emit matching `csrf_tag('/consent')` tokens. Load `:sessions` and `:route_csrf` before `:consent_kit` so consent choices cannot be forged by cross-site form posts.

## Audit logging

The default logger uses Ruby's stdlib `Logger` writing to `$stdout`. In production behind systemd, journald captures it automatically. Replace it for database storage:

```ruby
class DatabaseAuditLogger
  def record(event)
    ConsentRecord.create!(event)
  end
end

ConsentKit.configure do |c|
  c.audit_logger = DatabaseAuditLogger.new
end
```

Each event contains: `action`, `categories`, `policy_version`, `timestamp`, `ip_hash`, `user_agent_hash`, `user_id`, `consent_id`.

## Service options

| Option           | Required | Description                                              |
|------------------|----------|----------------------------------------------------------|
| `name`           | yes      | Symbol identifier.                                       |
| `category`       | yes      | One of the configured categories.                        |
| `url`            | no       | External resource URL.                                   |
| `local_asset`    | no       | Full path to a self-hosted asset (e.g. `/javascripts/foo.js`). |
| `inline`         | no       | Inline script content or lambda.                         |
| `scope`          | no       | `:global`, `:on_demand`, or `{ paths: [...] }`.          |
| `contacts`       | no       | Domains the service contacts. Wildcards allowed.         |
| `resource_type`  | no       | `:script` (default), `:style`, `:font`, `:image`, `:frame`. |
| `purpose`        | no       | Description shown in the preferences page.               |
| `privacy_policy` | no       | URL to the vendor's privacy policy.                      |
| `legal_basis`    | no       | `:consent` (default), `:contract`, `:legitimate_interest`. |


## Resource types and CSS

CSS can pull in third-party resources too: `@import`, `@font-face`, `background-image`, and so on. ConsentKit handles these by grouping registered services by `resource_type` and emitting the right CSP directive for each.

- `:script` controls JavaScript. Allowed via `script-src` and `connect-src`.
- `:style` controls external stylesheets. Allowed via `style-src`.
- `:font` controls fonts loaded from `@font-face`. Allowed via `font-src`.
- `:image` controls images loaded from CSS or HTML. Allowed via `img-src`.
- `:frame` controls iframes. Allowed via `frame-src`.

For `:font` and `:image`, you do not render an HTML tag. The CSS in your own stylesheet references the URL, and the CSP allowance is what lets the browser load it. Register the service so the domain ends up in the CSP and the user sees it in the preferences page.

For external stylesheets, place `<%== render_consented_styles %>` in your `<head>`.

The simpler answer for fonts is to self-host them. Drop the WOFF2 files into `public/fonts/` and reference them with relative URLs. No registration needed and no third-party request at all.

## Client-side gating

There is no client-side helper. Saving or withdrawing consent is a form POST followed by a redirect, so the page reloads and the server re-renders with the new state. Gate everything with the server helpers (`consented?`, `render_service`, `consented_assets`). Scripts that need to know the consent state at load time, for instance Google Consent Mode, get it from the server:

```erb
<script nonce="<%= consent_nonce %>">
  gtag('consent', 'default', {
    analytics_storage: '<%= consented?(:analytics) ? 'granted' : 'denied' %>'
  });
</script>
```

## Translations

ConsentKit ships with English, Swedish, German, French, Spanish, and Italian. The plugin adds the bundled `locales/*.yml` files to `I18n.load_path` on configure. To add a language, drop a YAML file in your app's `locales/` directory using the same key structure as `locales/en.yml` in this gem.

## Overriding the bundled views and CSS

The banner and preferences markup and CSS that ConsentKit ships are sensible defaults — replaceable when you need custom branding or layout.

### Override a template

The plugin loads Roda's `:additional_view_directories`, registering the gem's `views/` directory as a fallback. The host app's own `views/` is searched first, so dropping a file at the matching path overrides the bundled template:

```
your_app/
  views/
    consent_kit/
      _banner.erb         # overrides the gem's banner
      _preferences.erb    # overrides the popup preferences (card inside the popover)
```

A custom `_banner.erb` should keep two things: wrap the banner in `unless consent_recorded?` so it disappears once a choice is saved, and keep the `<div id="consent-preferences" popover>` wrapper so `popovertarget` buttons keep working. The popup preferences partial (`_preferences.erb`) is wrapped in a card with a close button so it looks right inside the popover. Hosts that want a standalone preferences page mount their own route (e.g. `r.get('consent') { view('consent_kit/preferences') }`) and supply that template themselves. Override only what you care about — the bundled template is used for any file you don't replace.

The helpers (`render_consent_banner`, `render_consent_preferences`) keep working unchanged — Roda's render plugin finds your template instead.

### Override the CSS

By default ConsentKit serves `/stylesheets/consent_kit.css` straight from the gem, from memory. To replace it, opt out and ship your own:

```ruby
ConsentKit.configure do |c|
  c.serve_bundled_assets = false
end
```

Then place your replacement where your app's `:public` plugin will serve it:

```
your_app/
  public/
    stylesheets/consent_kit.css
```

If you just want to *tweak* the bundled CSS (override a few rules), leave `serve_bundled_assets = true` and link your own additional stylesheet **after** `/stylesheets/consent_kit.css` in your layout. Equal-specificity rules in the later sheet win, every bundled rule keeps single-class specificity for exactly this reason.

For plain re-branding you don't need to override rules at all: the bundled sheet reads its colors, radii and font from `--consent-kit-*` custom properties defined on `:root`, so redefining those in your own sheet restyles the banner and preferences in one block:

```css
:root {
  --consent-kit-accent: #0b5fff;
  --consent-kit-danger: #b3261e;
  --consent-kit-font:   'Inter', system-ui, sans-serif;
}
```

## What ConsentKit does not do

- It does not block third-party requests made transitively by SDKs you load. You must declare contacts and rely on CSP.
- It does not handle user-generated content embeds. Sanitize those separately.
- It does not write your privacy policy text. It gives you the data to build one.
- It does not cover GDPR rights beyond consent (access, deletion, portability).

See `LEGAL.md` for the full compliance picture.

## License

MIT.
