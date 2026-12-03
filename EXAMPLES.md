# ConsentKit Examples

Concrete patterns for the situations you will hit in a real Roda app.

## Minimal setup

```ruby
# config/init/consent_kit.rb
ConsentKit.configure do |c|
  c.policy_version = '2026-04-10'
  c.ip_hash_salt   = ENV.fetch('CONSENT_IP_HASH_SALT')
  c.signing_key    = ENV.fetch('CONSENT_SIGNING_KEY')

  c.service :plausible,
            category: :analytics,
            local_asset: '/javascripts/plausible.js',
            contacts: ['plausible.io']
end
```

```erb
<%# views/layout.erb %>
<!DOCTYPE html>
<html>
<head>
  <link rel="stylesheet" href="/stylesheets/consent_kit.css">
</head>
<body>
  <%== yield %>
  <footer>
    <button type="button" popovertarget="consent-preferences">Cookie preferences</button>
  </footer>
  <%== render_consent_banner %>
  <%== render_consented_scripts %>
</body>
</html>
```

`render_consent_banner` is unconditional: it renders the open banner only while no consent is recorded, and always renders the preferences popover that the footer button opens.

```ruby
# app.rb
class App < Roda
  plugin :render, escape: true, layout: 'layout'
  plugin :consent_kit

  route do |r|
    r.hash_branches
    r.root { view('home') }
  end
end
```

That is a complete compliant setup for a small site.

## Google Analytics with consent mode

```ruby
c.service :google_analytics,
          category: :analytics,
          url: 'https://www.googletagmanager.com/gtag/js?id=G-XXXX',
          contacts: %w[www.googletagmanager.com www.google-analytics.com],
          purpose: 'Site usage analytics',
          privacy_policy: 'https://policies.google.com/privacy'
```

```erb
<%# The consent state is known server-side, render the gtag default from it.
    Saving consent reloads the page, so no client-side update call is needed.
    The nonce is required: the gem's CSP has no unsafe-inline. %>
<script nonce="<%= consent_nonce %>">
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('consent', 'default', {
    'analytics_storage': '<%= consented?(:analytics) ? 'granted' : 'denied' %>',
    'ad_storage': 'denied'
  });
</script>

<%== render_consented_scripts %>
```

## Stripe on checkout pages only

```ruby
c.service :stripe_js,
          category: :necessary,
          url: 'https://js.stripe.com/v3/',
          scope: { paths: ['/checkout/*'] },
          contacts: ['*.stripe.com', '*.stripe.network'],
          purpose: 'Payment processing',
          legal_basis: :contract,
          privacy_policy: 'https://stripe.com/privacy'
```

```erb
<%# views/checkout/payment.erb %>
<%== render_service(:stripe_js) %>

<form id="payment-form">
  <div id="card-element"></div>
  <button type="button" id="submit-button">Pay</button>
</form>
```

The script loads on `/checkout` and `/checkout/anything`. On any other path, the registry refuses to render it and the CSP blocks it.

## YouTube embed with placeholder

```ruby
c.service :youtube,
          category: :social,
          contacts: ['*.youtube.com', '*.ytimg.com', '*.google.com'],
          purpose: 'Video embeds'
```

```erb
<% if consented?(:social) %>
  <iframe
    width="560"
    height="315"
    src="https://www.youtube.com/embed/<%= video_id %>"
    frameborder="0"
    allowfullscreen></iframe>
<% else %>
  <div class="video-placeholder" data-video="<%= video_id %>">
    <p>This video is hosted on YouTube.</p>
    <form action="/consent" method="post" class="consent-banner__form">
      <%== csrf_tag('/consent') if respond_to?(:csrf_tag) %>
      <input type="hidden" name="return_to" value="<%= request.fullpath %>">
      <%# Grant :social on top of what is already consented, nothing more.
          The button says social, so the form must not sneak in other categories. %>
      <% (consented_categories.map(&:to_s) | ['social']).each do |cat| %>
        <input type="hidden" name="categories[]" value="<%= cat %>">
      <% end %>
      <button type="submit">Allow social embeds and load video</button>
    </form>
  </div>
<% end %>
```

## Self-hosted fonts (no consent needed)

Drop the font files into `public/fonts/`. In your CSS:

```css
@font-face {
  font-family: 'Inter';
  src: url('/fonts/inter-regular.woff2') format('woff2');
}
```

No service registration needed. Nothing leaves your domain.

## Google Fonts (CDN-hosted, requires consent)

If you cannot self-host, register the service so the CSP allows the domains and the user sees the choice in preferences.

```ruby
c.service :google_fonts,
          category: :functional,
          resource_type: :font,
          contacts: ['fonts.googleapis.com', 'fonts.gstatic.com'],
          purpose: 'Web fonts',
          privacy_policy: 'https://policies.google.com/privacy'
```

In your CSS:

```css
@import url('https://fonts.googleapis.com/css2?family=Inter&display=swap');
```

The `@import` only succeeds when the CSP `style-src` allows `fonts.googleapis.com`, and the font files only load when `font-src` allows `fonts.gstatic.com`. ConsentKit puts both in the right directives once the user consents to `:functional`.

Note: this approach has the side effect that your CSS will fail to load fonts on first visit. The page renders with system fonts until consent is given, then re-fetches. Self-hosting avoids this entirely.

## Adobe Typekit (third-party stylesheet)

```ruby
c.service :typekit,
          category: :functional,
          resource_type: :style,
          url: 'https://use.typekit.net/abc123.css',
          contacts: ['use.typekit.net', 'p.typekit.net', 'use.typekit.com'],
          purpose: 'Web fonts',
          privacy_policy: 'https://www.adobe.com/privacy/policy.html'
```

Then in your layout `<head>`:

```erb
<%== render_consented_styles %>
```

The `<link rel="stylesheet">` tag only renders when the user has consented to `:functional`.

## Background image from a third-party CDN

```ruby
c.service :unsplash_hero,
          category: :functional,
          resource_type: :image,
          contacts: ['images.unsplash.com'],
          purpose: 'Hero image hosting'
```

In your CSS:

```css
.hero {
  background-image: url('https://images.unsplash.com/photo-123456');
}
```

No HTML rendering needed. The CSP `img-src` directive controls whether the browser fetches the image. Without consent, the background simply does not load.

## Database-backed audit logger

```ruby
# models/consent_record.rb (Sequel)
class ConsentRecord < Sequel::Model
  # columns: action, categories, policy_version, timestamp,
  #          ip_hash, user_agent_hash, user_id, consent_id
end

# config/init/consent_kit.rb
class DatabaseAuditLogger
  def record(event)
    ConsentRecord.create(
      action: event[:action].to_s,
      categories: event[:categories].join(','),
      policy_version: event[:policy_version],
      timestamp: event[:timestamp],
      ip_hash: event[:ip_hash],
      user_agent_hash: event[:user_agent_hash],
      user_id: event[:user_id],
      consent_id: event[:consent_id]
    )
  rescue StandardError => e
    warn "[consent_kit] audit failure: #{e.message}"
  end
end

ConsentKit.configure do |c|
  c.audit_logger = DatabaseAuditLogger.new
end
```

If audit writes fail, log the error but do not break the user's consent action. The user's choice is more important than the audit record in the moment.

## Per-locale banner

ConsentKit ships with English, Swedish, German, French, Spanish, and Italian. The plugin adds these to `I18n.load_path` on configure.

Add more locales by dropping YAML files in your app's `locales/` directory:

```yaml
# locales/da.yml
da:
  consent_kit:
    banner:
      title: "Cookies på dette websted"
      message: "Vi bruger cookies. Nogle er nødvendige, andre er valgfrie."
      accept_all: "Acceptér alle"
      only_necessary: "Kun nødvendige"
      customize: "Tilpas"
```

Wire up the [roda-i18n](https://github.com/kematzy/roda-i18n) plugin in your app and the banner translates automatically.

## Footer button to preferences

```erb
<footer>
  <button type="button" popovertarget="consent-preferences">Cookie preferences</button>
</footer>
```

This is required: users must be able to change their mind without hunting for it. The button opens the preferences popover that `render_consent_banner` emits on every page, no route and no JavaScript involved. There is no `GET /consent`, a plain link there 404s unless you mount that route yourself.

## Detecting policy version drift

When you change which categories exist or which services are in each, bump the version:

```ruby
ConsentKit.configure do |c|
  c.policy_version = '2026-05-01'
end
```

The version is embedded in the signed cookie. On the next request, ConsentKit notices the version no longer matches and treats the cookie as absent — so `consent_recorded?` returns false and `render_consent_banner` shows the banner again for every existing user. No extra layout code required.

## Testing the registry in CI

```ruby
require 'consent_kit'

RSpec.describe ConsentKit.registry do
  it 'has at least one analytics service' do
    expect(ConsentKit.registry.by_category(:analytics)).not_to be_empty
  end

  it 'declares contacts for every external service' do
    ConsentKit.registry.each do |service|
      next unless service.url
      expect(service.contacts).not_to be_empty,
        "#{service.name} has no contacts declared"
    end
  end
end
```

A CI grep that fails if anyone adds a raw `<script src="https://` to a view file:

```bash
#!/bin/bash
if grep -rE '<script[^>]+src="https?://' views; then
  echo "Found unregistered third-party script. Use ConsentKit#service instead."
  exit 1
fi
```
