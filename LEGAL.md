# Legal documentation requirements

ConsentKit handles the technical mechanics of cookie consent. The legal compliance picture is wider. This document lists what your project still needs to produce or maintain alongside the extension.

I am not a lawyer. Treat this as a checklist, not legal advice. For production sites, especially in strict jurisdictions like Germany or France, get a privacy lawyer or DPO to review.

## Laws that apply

- **GDPR** (EU Regulation 2016/679). Governs personal data processing. Applies to anyone processing data of EU residents, regardless of where the company is based.
- **ePrivacy Directive** (2002/58/EC, the "cookie law"). Governs storage and access on the user's device. Implemented per member state, so the exact rules vary.
- **National implementations**. Germany's TTDSG, France's Loi Informatique et Libertés, UK's PECR. Some are stricter than the EU baseline.
- **DPA guidance**. CNIL (France), BfDI and state DPAs (Germany), ICO (UK), DPC (Ireland), Garante (Italy) all publish binding guidance.

## What you must have, beyond the extension

### 1. A privacy policy

Required by GDPR Article 13. Must include:

- Identity and contact details of the data controller (your company).
- Contact details of the DPO if you have one.
- The purposes and legal basis for each kind of processing.
- Categories of personal data collected.
- Recipients or categories of recipients (your subprocessors).
- Any transfers to non-EU countries and the safeguards used.
- Retention periods or the criteria used to determine them.
- The user's rights: access, rectification, erasure, restriction, portability, objection.
- The right to withdraw consent and to lodge a complaint with a DPA.
- Whether providing the data is required and the consequences of not providing it.
- Any automated decision-making, including profiling.

ConsentKit's service registry gives you the raw data for the cookie section: which services run, what they contact, what category they fall into, links to their privacy policies. You still need to write the rest.

### 2. A cookie policy or cookie section

Often a subsection of the privacy policy, sometimes a separate page. Must list:

- Every cookie or storage item set, including its name, purpose, duration, and whether it is first-party or third-party.
- Each third-party service, what it does, and a link to its privacy policy.
- How users can manage or withdraw consent.

The ConsentKit preferences page partially covers this, but you typically also need a static page that search engines can crawl. Generate it from the registry on build.

### 3. A record of processing activities (Article 30)

Required for any organization that processes personal data regularly, has more than 250 employees, or processes sensitive data. This is an internal document, not public. It must list:

- The name and contact details of the controller.
- The purposes of processing.
- A description of categories of data subjects and personal data.
- Categories of recipients.
- International transfers.
- Retention schedule.
- A general description of security measures.

ConsentKit does not produce this. Maintain it in a wiki or document repository.

### 4. A subprocessor list

GDPR Article 28 requires you to disclose your subprocessors and notify users when they change. The ConsentKit service registry is a good source: every entry with a `contacts` list and `privacy_policy` is effectively a subprocessor disclosure. Export it as a public page at `/subprocessors`.

### 5. Data Processing Agreements (DPAs) with each subprocessor

Required by GDPR Article 28. Most large vendors (Google, Stripe, AWS) provide a standard DPA you accept through their dashboard. Smaller vendors may need you to send them yours. Keep signed copies.

### 6. Standard Contractual Clauses for non-EU transfers

If a subprocessor is outside the EU/EEA and not in an adequacy-decision country, you need SCCs (the 2021 EU Commission version) plus a Transfer Impact Assessment. Stripe, Google, Meta all publish their SCCs. Keep references in your records.

### 7. A consent audit trail

Required to prove valid consent under GDPR Article 7(1). Must show:

- Who consented (a hashed identifier, not necessarily a name).
- When they consented.
- What they consented to (categories and policy version).
- How they consented (which banner version, which interaction).
- Whether and when they withdrew.

ConsentKit's audit logger writes this. The default writes to the application log, which is not durable enough for compliance. Replace it with database or object storage in production. Retain records for as long as the consent is active plus a reasonable buffer (CNIL suggests at least the duration of the consent itself).

The consent cookie itself is HMAC-signed with `signing_key`, so a user who edits the categories in DevTools cannot make the server (or the audit trail) believe they consented to something they did not. The signed cookie also embeds `policy_version`, so a version bump automatically re-prompts every existing user without an extra check in your layout.

### 8. A Data Protection Impact Assessment (DPIA)

Required under Article 35 for "high risk" processing: large-scale tracking, profiling, sensitive data, monitoring of public spaces, etc. A typical marketing site does not need one. A site with extensive user tracking, ad targeting, or profiling does.

### 9. A breach notification process

GDPR Article 33 requires you to notify the relevant DPA within 72 hours of becoming aware of a personal data breach. You need a written process, not just intent. ConsentKit does not help with this directly, but the audit log can be relevant evidence.

## Banner UX requirements

Your banner must satisfy these to count as valid consent:

- **Freely given**. No cookie walls. Users can use the site after rejecting.
- **Specific**. Per category, not one global toggle for all non-necessary cookies.
- **Informed**. Each category and service is described before the user accepts.
- **Unambiguous**. An affirmative action is required. No pre-ticked boxes, no "continue browsing means you accept".
- **Symmetric**. Reject must be as easy as accept. A "Reject all" button at the same level as "Accept all" is the standard the CNIL and most DPAs require. Hiding "Reject" behind a "Manage preferences" link is a violation.
- **Withdrawable**. A persistent link in the footer or settings to change preferences.
- **Re-promptable**. When you change which services or categories are used, ask again.

The default ConsentKit banner satisfies these. Do not modify it to hide the reject button or you lose compliance.

## What ConsentKit does NOT cover

- Writing the privacy policy text.
- The Article 30 record of processing.
- Signing DPAs and SCCs with vendors.
- Vendor selection (whether a US-based service is acceptable for your data).
- Data subject access requests, erasure requests, portability requests.
- Marketing email consent (requires a separate opt-in flow).
- Age verification for users under 16 (or younger depending on member state).
- Anonymization or pseudonymization of data in your own database.
- Logging IP addresses in your web server (often raised in audits).
- Sanitizing user-generated content for embedded trackers.
- Server-side analytics that do not involve cookies.

## Practical compliance checklist

For a typical SaaS or marketing site using ConsentKit:

1. Install ConsentKit and register every third-party service in your initializer.
2. Set strict scopes for payment SDKs and other "necessary on specific pages" services.
3. Replace the default audit logger with a database-backed one.
4. Write a privacy policy. Use the registry as your source for the cookie section.
5. Generate a subprocessor list page from the registry at `/subprocessors`.
6. Add a "Cookie preferences" link to your footer pointing at `/consent`.
7. Sign DPAs with every vendor that processes user data.
8. Verify SCCs are in place for non-EU vendors.
9. Set up your Article 30 record in an internal document.
10. Write a breach notification process.
11. Audit periodically: load the site in a clean browser, list all cookies and connections, compare against the registry.
12. Re-audit when you upgrade SDK versions or add vendors.

## References

- GDPR full text: https://gdpr-info.eu
- ePrivacy Directive: https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX:32002L0058
- CNIL cookie guidance: https://www.cnil.fr/en/cookies-and-other-tracking-devices
- ICO cookie guidance: https://ico.org.uk/for-organisations/direct-marketing-and-privacy-and-electronic-communications/guide-to-pecr/cookies-and-similar-technologies/
- EDPB guidelines on consent: https://edpb.europa.eu/our-work-tools/our-documents/guidelines/guidelines-052020-consent-under-regulation-2016679_en
