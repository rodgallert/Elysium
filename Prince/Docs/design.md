# Prince v0.1 design

**Status: draft.** Not approved yet; it awaits a `Design approved:` comment from the PO on #158 (no link yet; the PR description and this line will link to the comment once it exists; `Docs/workflow.md`, "Specs and tests"). Phase 1 of `ROADMAP.md`, filed under #157. The rules for this document are in `Docs/workflow.md`, "Product-first design": it states what Prince v0.1 is, the flows that decide what the shared services must offer, and the list of services with what Prince expects from each. Each service is then designed against this list (Phases 2 to 4 and the phases added for Vitae and Haven) and Prince is built last.

Prince is an app where people manage and sell digital products. A **producer** (the seller, for example a digital influencer) signs up, sets up where they get paid, creates a **product** (name and image) and one or more **offers** for it, and publishes a checkout link. A **buyer** opens the link, fills a short form, pays, and gets access to what they bought.

Vocabulary used below:

- **Offer:** a price linked to a product. A product can have several active offers with different prices, and has one **main offer**. An offer carries a price and, optionally, a "from" (reference) price shown next to it like a sale.
- **Stub:** the opaque link slug that points at one offer. The producer publishes it (Instagram, YouTube, anywhere); the checkout resolves it.
- **Order:** one buyer's attempt to buy one offer. Its states are `pending`, `paid`, `canceled`, `refunded`, `denied` and `chargeback`, plus a **dispute flag** that can be set while the order is paid. An order may carry a nullable link to a **parent order** (see `Data owned by Prince`).
- **Payment attempt:** one try to collect an order's money at one payment gateway. An order has one or more attempts (failover, below); at most one wins.
- **Prince BFF:** Prince's backend-for-frontend. Every Prince-specific rule (offers, prices, fees, access grants, settings, the producer score) lives here, never in a shared service (`Docs/workflow.md`, "Generic services, product rules in the product's BFF").
- **Producer** and **buyer** are roles, not account types. An account is a *producer* once the Prince BFF has created its producer profile (F1, step 5), which needs the account to have activated Prince; activating Prince alone does not make a producer. An account is a *buyer* when it holds an access grant. One account can be both. A buyer who opens the producer app without a profile sees their purchases and a "start selling" action that creates the profile (F1, step 5); they have no producer pages until then.
- **Checkout:** built inside Prince's boundary behind a generic "payable" contract (an opaque amount, currency, allowed payment methods, reference and return address; no products, offers or upsells), and extracted into a shared service when a second product needs it (PO decision, 2026-12-01; see `Decisions`). It is not listed as a shared service.

## Scope

**v0.1 goes from a producer signing up to the first paid sale, the buyer's access grant and the delivery.** In order: a producer signs up, sets up payout and identity data and is accepted by at least one payment gateway, creates a product and an offer, publishes the offer's stub; a buyer opens it, pays by **Pix or card** (card fields hosted by the payment gateway), the order becomes paid, access to the product is granted, the buyer's Masquerade account is created with prefilled data and no password, and the buyer gets a confirmation page and emails with the delivery and an activation link. Refunds (full only) and chargebacks are part of v0.1 because they reverse a paid order.

**What v0.1 sells** (PO decision, 2026-12-01): **ebooks** (a file kept in Haven, delivered through a signed, expiring link) and **access to a course on a vetted external video platform** (a link the producer provides, for example an unlisted YouTube video, delivered after payment; the risk that the buyer shares that link is accepted and written down here). Courses in Prince's own member area, and external member areas notified by webhook, come in v0.3.

**Delivery in v0.1** is the confirmation page plus emails. There is no member area yet.

**Payments through several gateways** (PO decisions, 2026-12-01): Vitae executes payments through more than one payment gateway, chosen on the fly, so that a gateway that is down can be replaced by another. v0.1 needs two sandbox gateways. How the choice and the failover behave is in F5, F6 and the Vitae row of `Service list`. Which gateways is the open spike #160.

**Moved out of v0.1** (PO decisions, see `Decisions`):

| Item | Version |
|---|---|
| Withdrawals (a producer asking for a payout) and faster withdrawals for producers with a long-standing score | v0.2 and later |
| Boleto | v0.2 |
| The upsell funnel (buying an offer leads the buyer to another offer set up by the producer) and one-click purchases | v0.2 |
| The Angular back office | v0.2 |
| The producer score (0 to 100, with lower rates for high-rated producers) | v0.3 |
| Courses in Prince's member area and external member areas by webhook | v0.3 |
| Size of the rolling reserve | decided in v0.2 |

**Why this cut.** The PO ranked what someone looking at Elysium should come away believing the PO can do: 1. product thinking, 2. distributed systems, 3. security, 4. the payments domain, 5. DevOps and the supply chain, 6. several stacks (PO decision, 2026-12-01). A v0.1 that is one complete, coherent path from sign-up to a delivered sale shows product thinking first; the same path crosses several services over messages (distributed systems) and carries the account and token rules (security). Withdrawals, boleto, the funnel and the score are payments depth that the ranking places below that; each would add a second product on top of the first, so they wait.

**Frontends** (PO decisions, 2026-12-01): one stack per app, with server-side rendering where relevant. The producer app is Vue, the checkout is React with server-side rendering, the back office is Angular (v0.2), and Masquerade's screens are Razor Pages.

**What Prince is not** in v0.1: it holds no card data and no personal data (see `Data owned by Prince`), it is not a payment facilitator design (the platform's legal role in a sale is out of this document), and it does not decide any shared service's internals.

## Data owned by Prince

Each kind of data has exactly one owner. Prince's own database is Postgres (PO decision; `Decisions`) and holds **no personal data**: no names, emails, CPF, phone numbers, addresses or bank details of buyers or producers. Anything Prince needs to show about a person it reads through Masquerade's API, with a short cache at most (`Docs/platform-design.md`, section 5.3); the cache names Masquerade as its source and expires, and nothing is persisted from it. Deleting a person's personal data is Masquerade's job and leaves no copy in Prince.

| Data | Owner | Notes |
|---|---|---|
| Login methods, passwords, sessions, activation tokens | Masquerade | Never visible to Prince. |
| Producer personal data: name, email, **CPF**, and the rest of the profile data | Masquerade | Read by Prince through Masquerade's API with the user's token or Prince's client token (token audience: Masquerade's API). Never stored in Prince. The producer's CPF is needed in v0.1 (payee registration, F11). |
| Producer payout and identity (KYC) data: legal name, CPF, bank account or Pix key, and what the gateways need to accept a payee | Masquerade | Entered on Masquerade's own screen (F11). Sent in flight to Vitae for registration and not kept there. |
| Buyer personal data: name, email, CPF | Masquerade | Created at purchase through Masquerade's API with prefilled data and no password (F7). CPF is **always** collected, because invoices are issued (PO decision, 2026-12-01); it passes through checkout in flight to Masquerade and is not stored by Prince. Never logged. |
| Which apps an account has activated, and which app requested the account's creation | Masquerade | Per `Docs/platform-design.md`, section 5. |
| Producer profile that is not personal data (store name shown on checkout, settings) | Prince's database | The store name is Prince brand data (decision 48); the producer's legal name stays in Masquerade. |
| Products (name, description, reference to the image) | Prince's database | The product image file is owned by Haven; Prince keeps its opaque reference. |
| Product delivery content: the reference to the ebook file in Haven, or the external video link the producer provides | Prince's database | The ebook file itself is Haven's. The external link is not personal data; it is only shown after payment (F7). |
| Offers: price, reference price, enabled payment methods, order of creation, active or inactive, stub | Prince's database | Offers are **deactivated, never hard-deleted**. The product's main offer is a reference that may point at an inactive offer. The stub is an opaque random slug of at least 64 bits that cannot be guessed. |
| Orders: buyer account id, offer id, **offer snapshot** (price, reference price, methods, platform fee terms at the time), **order price**, **amount paid**, **split rates** applied, state, dispute flag, nullable **parent order** id, and, copied at approval, the winning payment reference and gateway id with that gateway's rates | Prince's database | The buyer is an opaque Masquerade account id; no personal data. The parent-order link is empty in v0.1 and lets the v0.2 funnel and one-click purchases add a second order without migrating money data. |
| Access grants (which account may use which product) | Prince's database | A Prince rule, kept in the BFF. |
| **Settings:** a key/value table with typed, validated values, every change audited and defaults seeded at deploy | Prince's database | Holds the platform fee terms (below), the refund window (default 7 days), the Pix QR expiry (default 30 minutes, within what the gateway allows) and the ordered gateway preference. A change is fast and easy: no deploy. Orders store the rates they were charged. |
| Fee terms per payment method | Prince's database (in settings) | Card: a percentage plus a flat fee per sale, plus the kept instalment interest. Pix: a flat fee plus a percentage. |
| Payment attempts (attempt id, order reference, attempt number, gateway, state), gateway events (raw payload, unique per gateway and event id), settlements per attempt, saved-card tokens (later) | Vitae | Prince keeps only the winning payment reference and gateway id. Instalments settle in parts, so settlements are a child table of the attempt. Vitae owns payments (attempts and settlements); Harpy owns balances. **Raw gateway payloads may hold the payer's name, CPF or email**, so Vitae removes those fields from the payload before storing it where the adapter can identify them, and treats what remains as personal data held under this stated exception: encrypted at rest, readable only by Vitae's service and an audited operator role, never logged, and deleted after a retention period set in Vitae's settings (default 90 days, adjustable). |
| Payee records: per producer account id and gateway, the gateway's recipient id and onboarding status | Vitae | Only ids and status, no personal data (F11). |
| The ordered gateway list Prince sent for each request and the reason for each failover | Vitae | An audit trail. |
| Card numbers and CVV | The payment gateway | Never reach Prince, Vitae or Elysium (hosted fields, F6). |
| Balances, ledger entries, holds, a clearing account per gateway | Harpy | Ids and labels only, no personal data. The ledger's accounts are opaque references. |
| Email messages sent and their delivery status | Herald | Recipient address comes from Masquerade at send time. |
| Product image files and ebook files | Haven | Prince stores the opaque file reference. |
| **Gateway cost rates:** per gateway and payment method, what the gateway charges (percentage and flat fee) | Prince's database (in settings) | Maintained by a Prince admin through settings, changes audited. Copied to the order at approval with the winning gateway. Vitae records the **actual** fee per attempt as the gateway reports it; the rates in settings are the expectation, the actual fee is Vitae's. |
| **Settlement-date rule table:** per gateway and method, how many days after approval money is released | Vitae | Used only when a gateway gives no date; the settlements table records whether each date came from the gateway or from the rule. Maintained as Vitae configuration and changed by deploy. |
| **Producer's acceptance of the terms:** producer account id, terms version, date and time accepted (the terms make the producer responsible for a genuine "from" price) | Prince's database | An opaque account id only. The terms text is Prince's and versioned; a new version needs a new acceptance before publishing. |
| Withdrawal requests | Not in v0.1 | v0.2. |

**Order states** are the order's own (PO decision): `pending`, `paid`, `canceled`, `refunded`, `denied`, `chargeback`, with a dispute flag. Money states (what is held and what is available) belong to Harpy, not to the order; attempt and settlement states belong to Vitae. Allowed transitions: `pending` to `paid`, `canceled` or `denied`; `paid` to `refunded` or `chargeback`; no other. A message that would move an order backwards or sideways is ignored (F5 to F10).

## Main flows

Conventions for every flow:

- **Prince BFF** is Prince's own backend and is not a shared service; steps that only it performs say so. Frontends reach every API through **Keeper**, which checks the token; every service validates the token itself again (`Docs/platform-design.md`, section 20). No flow skips authentication except through the one exception below, and no flow reads another service's database.
- **Public routes (PO decision, 2026-12-01, decision 49):** buyers have no account until after the purchase has gone through, so the checkout must be reachable anonymously. This is a written exception to section 20, which allows no exemption other than health checks: Keeper holds an **explicit allowlist of public routes** (the checkout's stub page and public reads, the checkout submit, the order-state poll, each with its own rate limit), and **gateway webhooks are authenticated by their signature**, verified by the service that receives them (Vitae). Everything else needs a token. Behind the allowlist the checkout calls the BFF with its own service token, so no service accepts an unauthenticated call. The platform-design update for this exception is in the follow-up docs ticket.
- **Access:** each flow that reads or writes personal data does so through Masquerade's API and names the token it needs. The Prince BFF uses the signed-in person's token where there is one, and its own service (client-credentials) token for the steps that run without a person (buyer account creation, webhook handling). The audience is the called service's API: Masquerade's, Vitae's, Harpy's, Herald's and Haven's each have their own, and the BFF holds a client-credentials token per audience. A service learns which app is calling from the service token (its client id), never from a field in the request body.
- **Service down or slow:** each flow says what Prince does. A step never marks money as moved without a confirmed answer.
- **Idempotency:** each flow that moves money or creates a record says which service enforces "a repeated request has one effect".
- **Gateways:** Vitae does nothing but execute payments. Prince decides which gateways may be used and in what order, and sends that list with each request. Vitae never reroutes by itself outside that list.
- **Account states** used below: *none* (no account for that email), *created, not activated* (created at purchase, no password yet), *activated for another product* (an Elysium account that has not activated Prince), *activated for Prince*, *signed out* (any account with no session).

### F1. Producer sign-up (form or social)

1. The visitor opens Prince's producer app, which sends them to Masquerade's sign-up screen (Masquerade).
2. The visitor signs up with the form (email and password) or with Google (Masquerade).
3. Masquerade shows the Prince activation screen: which data Prince will receive, and a form for only the required fields still missing, including the CPF (Masquerade).
4. Masquerade records the activation and returns tokens to the producer app (Masquerade).
5. The Prince BFF creates the producer's profile when the person completes producer sign-up or chooses "start selling", and only from a valid token of an account that has activated Prince (Prince BFF; no shared service). The profile is what makes someone a producer.

Failure paths: Masquerade unreachable or slow, the producer app shows "sign-up isn't available right now, try again" and creates nothing; the BFF creates the profile only from a valid token. A failed Google sign-in returns to the sign-up screen with a neutral message. A closed browser between steps 2 and 4 leaves a Masquerade account without a Prince activation, which is the state *activated for another product* and is resumed at step 3 by F2.

Idempotency: creating an account and recording an activation are enforced by Masquerade (one account per email, one activation per account and product); the profile creation is enforced by the BFF (one profile per account id, repeated first call returns the same profile).

Result per account state: **the sign-up form gives the same answer for every email**, whether or not an account exists: the same "check your email" screen, status and timing (`Docs/platform-design.md`, section 7.4). The state-specific result comes **after the emailed link proves ownership**: *none*: the link continues sign-up to step 3; *activated for another product*: the link leads to sign-in, then step 3 (one account across products); *activated for Prince*: the email says an account exists and links to sign-in (F2); *created, not activated* (a buyer who is also becoming a producer): the email carries a new activation link, the person completes F8 first, then activates Prince; *signed out*: the visitor signs in (F2). With Google, Google's verified email is the proof, so the person goes straight to the state's result.

### F2. Producer sign-in

1. The producer app starts the OIDC sign-in at Masquerade (Masquerade).
2. The person signs in with password, Google or passkey (Masquerade).
3. If the account has not activated Prince, Masquerade runs the activation screen (F1, step 3), otherwise it returns tokens (Masquerade).
4. The producer app calls the BFF with the token through Keeper (Keeper); the BFF validates it and reads the display name through Masquerade's API (Masquerade, token audience: Masquerade's API). A person who has no producer profile sees their purchases and a "start selling" action (F1, step 5).

Failure paths: Masquerade unreachable: the producer app shows a "cannot sign in right now" page and keeps no session; already signed-in people keep working until their token expires, and calls that need a token check fail closed. A revoked session is refused by Keeper and by the BFF itself. Keeper unreachable: the app shows the same unavailable page.

Idempotency: n/a: sign-in creates no money or record in Prince.

Result per account state: **a failed password sign-in gives one message, status and timing** whether the email is unknown, belongs to an account created at purchase that has no password, or the password is wrong (`Docs/platform-design.md`, section 7.4); the sign-up link is always shown, and nobody is redirected to sign-up because an email is unknown. The state-specific results apply only after a successful authentication (password, passkey, or Google's verified email): *activated for another product*: activation screen (F1, step 3); *activated for Prince*: signed in; *signed out*: sign-in screen. An account created at purchase has no password, so its owner gets in only through the activation link (F8).

### F3. Create a product and an offer, with a main offer

1. The producer (signed in, F2) creates a product with a name and says what the buyer receives: an ebook file or a link to a course on an external video platform; the BFF stores it (Prince BFF).
2. The producer uploads the product image, and the ebook file when there is one; the app uploads to Haven with an upload permission issued through the BFF, and the BFF stores Haven's opaque file references (Haven). For a course the producer pastes the video link, which the BFF stores.
3. The producer creates an offer: a price, an optional reference ("from") price, and the payment methods to enable (Pix, card). The BFF validates the rules (price above zero, reference price not below the price) and stores the offer with a new opaque stub of at least 64 bits (Prince BFF).
4. The first active offer of a product becomes its main offer; the producer can change it (Prince BFF).
5. The producer deactivates an offer: it is marked inactive, never deleted. If it was the main offer, the BFF shows which active offer takes over (the newest one) and the producer confirms (Prince BFF).
6. The producer copies the stub's checkout link to publish it (Prince BFF). Before the first publish the producer accepts the terms, which make the producer responsible for a genuine "from" price (PO decision, 2026-12-01: "the producer should be held responsible for that, as we only provide means for them to sell their product"); the BFF records the acceptance with the terms version and the date (see `Data owned by Prince`) and refuses to publish without it (Prince BFF).

Failure paths: Haven unreachable or the upload rejected (wrong type or size): the product is saved without the file and shows "file not uploaded", and the producer retries; the product is never blocked on the image, but an ebook offer cannot be published without its file. BFF unreachable: the app shows the error and nothing is created.

Idempotency: creating a product or an offer from a retried request has one effect, enforced by the BFF with a client-supplied request key on each create; Haven enforces one file per upload.

Result per account state: only *activated for Prince* may create products; *activated for another product* is sent to activation (F1, step 3); *signed out* is sent to sign-in; a buyer account (*created, not activated*) is not a producer and has no producer pages. No personal data is read or written in this flow.

### F4. Open the checkout through an offer stub

1. The buyer opens the offer's stub link, served by the checkout (Checkout, inside Prince's boundary, rendered on the server; no shared service). Opening a link needs no sign-in: it is on Keeper's public-route allowlist.
2. The checkout asks the BFF to resolve the stub (Prince BFF). The BFF returns the offer's price, reference price, enabled methods and product name and image reference, as an opaque payable plus display data.
3. If the offer is inactive, the BFF looks for another active offer under the same product, newest first, and resolves to it (PO decision). If none is active, or the producer has no accepting gateway (F11), the checkout shows "not available right now".
4. The checkout loads the product image from Haven's public address (Haven).
5. **Price display** (PO decision, 2026-12-01): when the offer has a reference price, the checkout shows "De ~~R$ x~~ por **R$ y**": the reference price struck through and the price in bold, with no extra label (decision 48.1). A visually hidden text for assistive technology reads "Preço original R$ x, agora R$ y", in the same language as the page, and the strikethrough is not the only signal. For card instalments the checkout shows the instalment total with interest.
6. If card is enabled, the BFF asks Vitae for a **card session** at once: it passes the ordered list of gateways where the producer is onboarded and says whether instalments are needed; Vitae returns the first usable gateway and its hosted-field configuration (Prince BFF, Vitae). The page's content security policy lists only that gateway's domains, and the script address comes from a server-side allowlist.
7. The buyer fills the form: name, email and **CPF (always asked)** and chooses a payment method enabled in the offer (Checkout; no shared service).

Failure paths: an unknown, malformed or disabled stub returns the same neutral "not found" page as any other missing stub, so that stubs cannot be enumerated, and lookups are rate limited by Keeper. The BFF unreachable: the checkout shows a try-again page and no form. Haven unreachable: the page opens without the image. Vitae down or no usable gateway for cards: the card option is hidden and Pix stays (or "not available right now" if Pix is also off).

Idempotency: n/a: reading a stub changes nothing.

Result per account state: none applies yet; the buyer is not known until submit. A person who is already signed in on Masquerade is not asked to sign in; this does not change the form.

### F5. Submit the checkout and pay with Pix

1. The buyer submits the form. The checkout sends the BFF the stub, the buyer's data and the price the buyer saw (Prince BFF).
2. The BFF resolves the offer again. If the offer has changed since the buyer opened the page (price, methods or active state), the BFF refuses with a "conflict" answer, and the checkout shows the custom message (PO decision): something went wrong, and the buyer needs to fill in their payment information again (CPF and card). The refilled form shows the current price before the buyer pays again (PO decision, 2026-12-01). No order is created.
3. The BFF creates the order in `pending`, in one transaction with its outbox message, storing the offer snapshot, the order price and the platform fee terms (Prince BFF).
4. The BFF asks Vitae to create a Pix payment for the order's amount, with the ordered list of gateways where the producer is onboarded (Prince BFF, Vitae). Vitae writes a **payment attempt** (attempt number, chosen gateway, state) before calling the gateway, using the attempt as the idempotency key at the gateway, creates the Pix there with the QR expiry from Prince's settings (default 30 minutes, within the gateway's limit), and returns the Pix code, the QR image and the gateway used.
5. The checkout shows the Pix code and waits for the result; the page polls the BFF for the order state with the unguessable order reference returned at submit (Checkout; no shared service).
6. The buyer pays in their bank app. The gateway sends a webhook on that gateway's own path and secret; Vitae verifies its authenticity, checks the timestamp window, deduplicates by gateway and event id, checks that the event's gateway and payment id match a known attempt, re-fetches the payment's status from the gateway, and publishes "payment approved" with the payment reference and gateway id (Vitae).
7. The BFF handles the message in F7. If the Pix is not paid in time, Vitae publishes "payment expired" and the BFF moves the order `pending` to `canceled`.

**Pix failover.** If the gateway call at step 4 fails before any QR code was shown (a connection error, a timeout, an open circuit), Vitae closes that attempt and opens the next on the list, within the same request. Once a QR code has been shown to the buyer there is **no automatic failover**: the first code stays valid until it expires. If the buyer asks for a new code, Vitae closes the old attempt and issues a new one at the next gateway, and the page says "don't pay the old code". A **late payment on a closed attempt is refunded automatically and raises an alert**; a second approval for an order that already has a winner is also refunded. Only one attempt per order is live at a time and at most one wins, enforced in Vitae's database.

Failure paths: Vitae down or slow at step 4 with every gateway failing: the checkout shows "we couldn't create the payment, try again"; the order stays `pending` with no live attempt and is `canceled` once the unpaid time has passed. A gateway timeout leaves the attempt "unknown": it is reconciled with the gateway or expires, and is never rerouted. A gateway decline or error that is not technical: the order goes to `denied` and the buyer can start a new attempt, which is a new order. A webhook that never arrives: Prince's reconciliation job asks Vitae for the payment's status, and Vitae's daily reconciliation per gateway (Vitae is the only owner of reconciliation) matches references, amounts and fees against the gateway's reports; a pending Pix never marks the order paid on its own. A webhook for an amount or currency that doesn't match the order is refused by the BFF and flagged for a person to look at.

Idempotency: the same checkout submitted twice (double click, retry) creates one order, enforced by the BFF with a unique key per submit; one live attempt and at most one winning attempt per order, enforced by Vitae's database (unique constraints on order reference with attempt number, on gateway with payment id, and partial unique indexes for "live" and "won"); the idempotency key at a gateway is **per attempt**, never per order; a repeated webhook has one effect, enforced by Vitae with the gateway and event id and, again, by the BFF, which moves an order forward only.

Personal data: the buyer's name, email and CPF are sent to Masquerade (F7) and, as far as the gateway requires them for the payer, to Vitae and the gateway for that payment only. They are never written into Prince's database or logs.

Result per account state: *none*: proceeds; an email that already belongs to an account (*created, not activated*, *activated for another product*, *activated for Prince*): the order is created the same way and linked to that account in F7, with the same response, status and timing as for a new email and no sign of the account's existence on the checkout page; *signed out*: nothing changes, because paying needs no sign-in.

### F6. Pay with card (gateway-hosted fields)

1. The page opened in F4 already holds the card session (gateway, script and a policy for that gateway). The buyer submits the form with Card chosen; steps 1 to 3 are the same as F5, and the order records the platform fee terms (Prince BFF).
2. The card number, expiry and CVV are typed into fields rendered by the chosen gateway (**hosted fields**, PO decision), inside the checkout page. They never touch Prince's or Elysium's servers or JavaScript. One set of design tokens is mapped to each gateway's theming, so the fields look and tab the same on every gateway.
3. The gateway's script returns a one-time **card token** to the checkout (gateway; the browser talks to the gateway directly).
4. The checkout sends the token to the BFF, which asks Vitae to charge the order's amount with the token (Prince BFF, Vitae). Vitae writes an attempt before the call and uses the attempt as the idempotency key. The number of instalments, if any, is the buyer's choice among what the session's gateway allows.
5. The gateway answers: approved, denied, or needs extra authentication (3-D Secure). Vitae returns the immediate answer. A denial moves the order `pending` to `denied`; an approval is confirmed by the webhook and handled in F7. For 3-D Secure, see below.
6. The gateway's webhook reaches Vitae, which verifies it, applies the checks of F5, step 6, and publishes "payment approved" (Vitae).

**3-D Secure.** When the gateway asks for extra authentication, Vitae sets the attempt to "pending authentication" and returns the gateway's challenge (its hosted page or frame, an address from the same server-side allowlist). The checkout shows it with the text "confirm the payment with your bank" and keeps the order `pending`; the buyer completes the challenge at their bank. The result comes by webhook (F5, step 6): approved goes to F7; a failed or refused challenge moves the order to `denied`. If no result arrives within the wait set in Prince's settings (the same value as the Pix QR expiry, default 30 minutes; decision 48.3), Vitae expires the attempt, asks the gateway to cancel it where it can, and publishes "payment expired"; the BFF moves the order `pending` to `canceled`. **A result that arrives after that** is a late result on a closed attempt: an approval is refunded automatically with an alert, as for a late Pix. While a 3-D Secure attempt is pending there is never a failover, because the charge may already have happened. If the buyer closes the page, the order stays `pending` and the same rules apply; the buyer can start again from the link, which creates a new order.

**Card failover.** Vitae fails over to another gateway **only on a proven no-charge**: connection refused, a circuit already open, or an explicit error from before authorization. **Never on a decline**, so the checkout cannot be used to test stolen cards. A timeout leaves the attempt "unknown": it is reconciled with the gateway, never rerouted, and the buyer sees "we're checking, don't pay again". After a proven no-charge Vitae closes the attempt, opens a new card session at the next gateway where the producer is onboarded, and the checkout reloads with that gateway's own policy. Because the token belongs to the first gateway, the buyer retypes the card, with this text: "we switched to a backup payment connection; your card was not charged; please enter your details again". The page frame, amount, button and error messages stay Prince's; focus moves to the first field and a live region announces the change. If the new gateway changes the total (instalment interest differs, or instalments are not offered, in which case the option is removed, not disabled), the BFF re-quotes the total and the buyer confirms again before paying.

Failure paths: the gateway's field script fails to load: the checkout asks for a new card session; with none usable, "card payment is not available right now, try Pix". A declined or invalid card: the checkout stays on the form with the card fields cleared and the gateway's message mapped to a neutral text. The offer changed mid-checkout: same as F5, step 2. Vitae down or slow after the token was created: the charge is not made, the buyer sees "try again", and the token is single use so the buyer retypes the card. A charge made and the response lost: the retry for the same attempt returns the same result.

Idempotency: same as F5 (BFF one order per submit, Vitae one live and one winning attempt per order, one charge per attempt key, one effect per gateway event id). Money is never charged twice for one order; a second approval at another gateway is refunded automatically with an alert.

Result per account state: same as F5.

### F7. Payment approved: paid order, access grant, buyer account, emails

1. The BFF receives "payment approved" for an order, checks that the amount and currency match the order's snapshot, and moves `pending` to `paid` in one transaction with the access grant, the amount paid, the **winning payment reference and gateway id with that gateway's cost rates from Prince's settings** (copied now, at approval), and its outbox messages (Prince BFF). A message for an order already `paid` stops here (no second effect).
2. The BFF asks Masquerade to find or create the buyer's account with prefilled data (name, email, CPF) and **no password**, using its service token (audience: Masquerade's API); Masquerade takes the requesting app from that token, not from the request (Masquerade). Masquerade returns the account id. For an account that already exists it returns the existing id without changing it and without telling the caller whether it was new; the order is linked to that account.
3. The BFF attaches the access grant to that account id (Prince BFF).
4. **Masquerade decides whether an activation email is needed**: for an account not yet activated it issues the activation token and sends the activation email through Herald, on behalf of the requesting app taken from the service token (Masquerade, Herald); for an activated account it sends nothing. The BFF sends **one purchase email for every state**, because it never learns the state: what was bought, a link to Prince's access page (which asks for sign-in), and the line "if you have not activated your account yet, use the activation link we sent you" (Prince BFF, Herald, service token audience: Herald's API). The page and the BFF's answers never show whether the account was new.
5. The BFF records the sale in Harpy: the producer's share as held, the **gateway cost, the platform fee and the interest margin as separate entries**, against the winning gateway's clearing account, with the settlement dates read from Vitae's settlements for that attempt (the gateway's date first, Vitae's per-gateway rule table as fallback; the source is recorded) (Harpy, token audience: Harpy's API; Vitae, token audience: Vitae's API; idempotency key: the payment reference).
6. The access page delivers what was bought: for an ebook, the BFF asks Haven for a **signed, expiring link** to the file each time the buyer opens it; for a course, the producer's external video link (Prince BFF, Haven). The checkout page, polling the order state, shows the confirmation: what was bought, that emails have been sent, and nothing about whether the account was new.

Failure paths: the amount does not match: the BFF does not mark it `paid`, flags the order for a person, and no access is granted. Masquerade down or slow at step 2: the order is `paid` and the grant exists, but the buyer account is not yet linked; the BFF keeps a retry task and repeats steps 2 to 4 with backoff; the confirmation page says the emails may take a few minutes. Herald down: the emails are queued with the outbox message and sent later; the buyer can request a new activation link (F8). Harpy down: the order is `paid` and the money entries are retried from the outbox (a paid order must never be un-paid for a ledger outage). Haven down when the buyer opens an ebook: the page says "try again in a few minutes"; the grant stays.

Idempotency: a repeated "payment approved" for one order has one effect, enforced by the BFF (state machine plus a unique grant per order); creating the account is enforced by Masquerade (one account per email, repeated call returns the same id); the ledger write carries an idempotency key and is enforced by Harpy; each email is sent once per message id, enforced by Herald, and the activation token is single use (F8).

Personal data: name, email and CPF go to Masquerade only, through its API. The BFF stores only the account id. The external video link is a leak risk accepted by the PO: anyone who obtains the link can watch.

Result per account state: *none*: account created with no password, activation and purchase emails sent; *created, not activated* (a second purchase before activating): the same account is reused, a new activation email is sent, the previous link keeps working until used or expired; *activated for another product*: the account is reused; the same purchase email is sent, no activation email, and the buyer signs in as usual (Masquerade shows the Prince activation screen); *activated for Prince*: the account is reused and the grant appears for the next sign-in, with the same purchase email linking to sign-in (no activation token is needed); *signed out*: nothing changes, because the grant is on the account.

### F8. Buyer activation and first login

The activation link is the only way to prove email ownership; typing an email into a sign-in or sign-up screen never grants access (PO decision).

1. The buyer clicks the activation link in the email, which opens Masquerade's own activation page with the activation token as a parameter (Masquerade).
2. Masquerade checks the token: it must exist (found by hash), not be used, and not be expired (Masquerade).
3. If valid, Masquerade marks the email as verified, consumes the token, and asks the buyer to **set a password or a passkey** (Masquerade). The activation page offers no Google sign-in (PO decision, 2026-12-01, decision 50). The password or passkey is the buyer's first credential; there is no emailed password.
4. Masquerade runs the Prince activation screen for the fields still missing, and returns the buyer to Prince (Masquerade).
5. The buyer's session reaches Prince through Keeper; the BFF shows what the account has access to (the purchased products and their delivery) (Keeper, Prince BFF).
6. Afterwards, from the account settings while signed in, the buyer can link Google (Masquerade). Linking needs a signed-in session, as `Docs/platform-design.md` section 7.2 requires; the email provider the buyer uses makes no difference.

Failure paths: an expired, used or unknown token shows the same neutral page with "request a new link", which accepts an email and always answers "if there is something to activate, we have sent an email", whatever the email is (no account enumeration). A new link replaces the earlier one for that account. Masquerade unreachable: the activation page is unavailable and the link works again later, the token is not consumed until step 3 completes. Linking Google with an email different from the account's: allowed only from the signed-in settings page and never as proof of the activation.

Idempotency: consuming the token and setting the first password happen together and once, enforced by Masquerade (single use); a second click on a consumed link shows the neutral page.

Result per account state: *created, not activated*: the flow above; *activated for Prince* or *activated for another product* (the buyer already had an account): no activation link is issued (F7); a person who already has a password simply signs in (F2); *signed out*: the activation page needs no session, since the token is the proof.

Token rules (PO decision): a random value of at least 128 bits from a CSPRNG, stored only as a hash, single use, valid for about 24 hours, served on Masquerade's own activation page, and a neutral resend response. Exact lifetimes belong to Masquerade's design (Phase 2).

### F9. Full refund

1. A refund is requested for a paid order by **the producer or an admin** (PO decision, 2026-12-01), within the refund window from Prince's settings (default 7 days, accepted by the PO, 2026-12-01). The requester's identity comes from the token, never from the request. A **producer** may refund only an order whose offer belongs to that producer's account id; the BFF checks it, and a producer asking for another producer's order gets the same "not found" as for a missing order. An **admin** uses a protected admin API endpoint, reachable only through Keeper with a token that carries Masquerade's **admin role**, checked again by the BFF; there is no UI in v0.1 (decision 48.2). The BFF checks the order is `paid`, inside the window and not already refunded (Prince BFF, Masquerade's token and role).
2. The BFF asks Vitae to refund the full amount of the winning attempt, with the attempt and "refund" as the idempotency key (Prince BFF, Vitae). Vitae sends the refund **to the gateway that charged**. Partial refunds do not exist (PO decision).
3. The gateway confirms by webhook; Vitae verifies, deduplicates and publishes "payment refunded".
4. The BFF moves the order `paid` to `refunded`, and **revokes the access grant**, in one transaction with its outbox messages (Prince BFF). The buyer's Masquerade account stays active.
5. The BFF asks Harpy to reverse the sale's entries (Harpy, idempotency key: the refund reference).
6. The BFF asks Herald to send the buyer a refund email (Herald).

Failure paths: Vitae down, or the charging gateway down: the refund is **queued** and retried, never sent to another gateway; the order stays `paid` and the requester sees "refund queued". The gateway refuses the refund (for example outside the gateway's own window): the order stays `paid` and the reason is shown to the requester. A refund request outside the refund window is refused by the BFF. A refund webhook for an order that is not `paid`: ignored and flagged if the state is `canceled`, `denied` or `pending`. Harpy down at step 5: the refund is recorded, the reversal is retried from the outbox, and the order is `refunded` meanwhile.

Idempotency: one refund per order, enforced by the BFF (state machine) and by Vitae (idempotency key); one reversal per refund, enforced by Harpy.

Result per account state: the refund acts on the order, not on the buyer's account; it applies the same whether the buyer is *created, not activated*, *activated* or *signed out*, and the account stays active. Personal data: n/a: only the buyer's account id is used; the email goes out through Herald with the address read from Masquerade at send time.

### F10. Chargeback or dispute

1. The gateway notifies Vitae of a dispute opened on a payment; Vitae verifies, deduplicates and publishes "payment disputed" (Vitae).
2. The BFF sets the **dispute flag** on the paid order (Prince BFF) and asks Harpy to place the order's amount on hold (Harpy, idempotency key: the dispute reference).
3. If the dispute is decided for the buyer, the gateway sends "chargeback"; Vitae publishes it. The BFF moves the order `paid` to `chargeback`, clears the flag, **revokes access** (the Masquerade account stays active), and reverses the entries in Harpy (Prince BFF, Harpy). A chargeback can arrive after the money was released, and the producer's balance can go negative (see `Decisions`).
4. If the dispute is decided for the seller, Vitae publishes "dispute closed in our favour"; the BFF clears the flag and Harpy releases the hold; the order stays `paid`.

Failure paths: a dispute or chargeback for an order that is not `paid` is ignored and flagged. A chargeback that arrives before a dispute message sets the flag and the state at once (out-of-order messages move the state forward only). Harpy down: the order's state changes and the ledger writes retry from the outbox. A lost webhook: the reconciliation jobs (F5) find it. Disputes and chargebacks arrive from, and are answered to, the gateway that charged; if it is down they wait.

Idempotency: one dispute flag and one state change per gateway and event id, enforced by Vitae and again by the BFF; one hold and one reversal per reference, enforced by Harpy.

Result per account state: acts on the order, as in F9; no personal data is read. A producer whose balance is negative or whose order is disputed cannot withdraw (a v0.2 feature, PO decision), and the producer app shows the dispute flag on the order.

### F11. Producer payout onboarding (before the first sale)

A producer must be accepted by at least one payment gateway before any of their offers can take payments (PO decision, 2026-12-01). The flow follows F1 and F2 and precedes F3's publishing step (it sits last here only to keep the numbers in order).

1. The producer app sends the producer to Masquerade's payout screen, where they enter the payout and identity (KYC) data: legal name, CPF, and the bank account or Pix key (Masquerade, token audience: Masquerade's API).
2. For each gateway on Prince's ordered list, the BFF asks Vitae to **register the payee**, with the producer's account id as reference and the data read from Masquerade with the BFF's service token (audience: Masquerade's API), passed in flight to Vitae with a service token whose audience is Vitae's API (Prince BFF, Masquerade, Vitae). Vitae sends it to the gateway and keeps only the gateway's recipient id and the onboarding status.
3. The gateway checks the identity asynchronously (KYC). Its result arrives by webhook; Vitae verifies it, deduplicates it by event id, updates the payee status and publishes "payee accepted" or "payee rejected" with the producer reference and gateway (Vitae).
4. The BFF shows the producer each gateway's status in the producer app. Once **at least one** gateway has accepted, the producer's offers can be published and take payments; Prince routes only to gateways where the producer is onboarded (Prince BFF).

Failure paths: Masquerade down: the data cannot be read, the producer app shows "try again later", nothing is registered. Vitae down: registration is retried from the BFF's outbox and the status stays "pending". A gateway rejects the data: the status is "rejected" with a neutral reason, the producer corrects the data in Masquerade and registration is repeated. No gateway has accepted yet: the offer can be created but its stub shows "not available right now" (F4) and the producer app says why. A rejected payee never blocks the other gateways.

Idempotency: registering a payee is one effect per producer account id and gateway, enforced by Vitae; a repeated acceptance or rejection message has no further effect (Vitae's event ids, then the BFF).

Personal data: the payout and KYC data live in Masquerade only. They pass in flight through the BFF and Vitae to the gateway and are never stored or logged by either.

Result per account state: only *activated for Prince* can onboard; *activated for another product* is sent to activation (F1, step 3); *created, not activated* and *signed out* are sent to F8 or F2.

## Service list

Only shared services that a flow calls are listed. **Prince BFF** and the **checkout** are not shared services: the BFF holds Prince's rules (including the settings table and the order of gateways), and the checkout is built inside Prince's boundary behind a generic "payable" contract and extracted when a second product needs it (PO decision). No service below may carry a product word or a Prince rule. "Phase" is the proposed phase in `ROADMAP.md`; the PO's approval of this list sets the order. Vitae and Haven get phases before the Prince build; everything after the Prince build stays unnumbered, and the roadmap update is a follow-up docs ticket (PO decision, 2026-12-01).

| Service | Flows | Expectation from Prince | Minimum for v0.1 | Status | Phase |
|---|---|---|---|---|---|
| **Masquerade** (accounts) | F1, F2, F7, F8, F9, F11 | Sign-up and sign-in (form, Google, passkey) that answer the same for every email, per-app activation screens, tokens that Keeper and every service validate, an **admin role** carried in tokens, and linking a social login from the signed-in account settings. A service-token endpoint to **find or create an account with prefilled personal data and no password**, recording the requesting app **taken from the caller's service token**, idempotent by email, that never reveals whether the account already existed. **Activation tokens** (>= 128 bits, hashed, single use, about 24 hours) issued per account, the **activation email sent through Herald** on behalf of the requesting app, and an activation page that verifies the email, then asks for a first password or passkey (no social login there). A neutral "resend link" answer. It owns all personal data, including CPF with verification status, and the **payee identity and payout data** a person enters on its own screen; consumers read them through its API (token audience: Masquerade's API). When Masquerade is down, Prince fails closed on sign-in and retries account creation later (F7); it never keeps personal data as a fallback. | Account create and read by service token; activation token, email and page; password or passkey first login; Google linking from settings; app activation; CPF; payout and KYC data screen and read; the admin role. | Changed (design exists in `Masquerade/Docs/design.md`; additions: passwordless account creation by a service with the requesting app, activation email through Herald, first login, payout and KYC data) | 2 |
| **Keeper** (gateway) | F1 to F11 (every call from a frontend) | One entry point for every API: validates signature, audience, expiry and the revocation check, and routes to each app and service. A **per-route allowlist of public routes** for callers with no account yet, each with its own rate limit; a route type for **webhooks authenticated by a request signature** that the receiving service verifies; no other route skips authentication, and no address counts as identity. This is a new rule that section 20 of the platform design must state (decision 49). Role checks for admin-only routes. When Keeper is down the apps show an "unavailable" page; every service still validates every token it does receive. | Token and revocation check, routing, an explicit public-route allowlist with rate limits, signed-webhook routes, admin-role routes. | New (replaces Prince's nginx; Phase 3) | 3 |
| **Vitae** (payments) | F4, F5, F6, F9, F10, F11 | **Nothing but executing payments.** Called with a service token whose audience is Vitae's API; it owns attempts, settlements, payee records and the raw gateway events, and runs the **only** daily reconciliation per gateway (gateway reports against its own attempts and settlements), publishing mismatches as messages. A generic payment layer over several gateways. It takes, per request, an **ordered list of gateways** from Prince and an opaque amount and reference, and returns the gateway used and the attempts made. Each gateway adapter declares **capability flags** (for example "supports splits", "supports instalments") and Vitae filters the list by what the request needs. It writes a **payment attempt** before each gateway call; enforces in its database one live attempt and at most one winner per order, and a unique key per gateway and payment id; keys every gateway call by the attempt. It offers a **card session** (gateway and hosted-field configuration, a per-gateway content security policy and a script address from an allowlist), create Pix and card charges, a full refund to the charging gateway (queued while it is down), **register payee** per gateway keeping only recipient id and status, and payee status messages. A **passive circuit breaker** per adapter and method (only connection errors, timeouts and 5xx count, never declines), with a half-open probe. Card failover only on a proven no-charge, Pix failover only before the QR code is shown, an unanswered attempt is "unknown" and is reconciled. A late approval on a closed attempt and a second approval are refunded automatically with an alert. Verifies each gateway's webhooks (a path and secret per gateway, a timestamp window, event ids namespaced by gateway, the event's gateway must match the attempt's), re-fetches the status from the gateway, publishes "approved", "denied", "expired", "refunded", "disputed", "chargeback" and "payee accepted" or "payee rejected" with the payment reference and gateway id, keeps the raw gateway events (payer fields removed where identifiable, encrypted, access-limited, deleted after a retention period; see `Data owned by Prince`) and a **settlements table per attempt** (due date and amount, with the source of the date, using its per-gateway settlement-date rule table when the gateway gives none), and audits the gateway list it received and each failover reason. Separate secrets per gateway and environment, with a rotation runbook. Card instalment interest is kept by the platform only at gateways that allow splits. No product words; a fake gateway exists for tests only; one contract test suite that every adapter and the fake must pass. When Vitae is down, Prince shows "try again" and moves no order to `paid`. | Pix and card (hosted fields) on **two sandbox gateways** with failover, full refund, register payee, webhook verification and dedupe, dispute and chargeback messages, attempts, breaker, audit. | New | A phase before the Prince build (number set by the roadmap follow-up) |
| **Harpy** (ledger) | F7, F9, F10 | Called with a service token whose audience is Harpy's API; it owns balances, holds and ledger entries (money states) and nothing about gateways beyond opaque account labels. A double-entry ledger of opaque accounts: record a movement of integer minor units with an idempotency key; place an amount on hold against an account and release it; reverse an entry. A **clearing account per gateway**, and separate entries for **gateway cost, platform fee and interest margin**. It runs no reconciliation of its own; Vitae's reconciliation is the only one, and the producer app reads balances through the BFF, which checks the account is the signed-in producer's. Ids and labels only, no personal data. Prince keeps the rules (what share, what fee, when a hold ends). When Harpy is down, Prince keeps the order's state and retries the ledger writes from its outbox; a ledger outage never un-pays an order. | Record a sale's entries, hold and release, reverse; a balance read for a read-only balance in the producer app; no withdrawals (v0.2). | New | 4 |
| **Herald** (notifications) | F7, F8, F9 | Send an email from a template to a recipient address given by account id, resolved from Masquerade at send time, once per message id, on behalf of a requesting app taken from the caller's service token (the accounts service sends activation emails; each app sends its own transactional emails); report delivery status; no personal data kept beyond sending. Prince keeps the content rules (what its emails say). When Herald is down, messages wait in the outbox and are sent later; the buyer can request a new activation link. | Transactional email: an activation link, a purchase confirmation, a refund notice. | New (basics are planned with Masquerade in Phase 2) | 2 for the basics; the rest before the Prince build |
| **Haven** (files) | F3, F4, F7 | Store a file under an opaque reference; accept an upload with a short-lived permission; serve public files (for example images) by reference; keep private files and issue a **signed, expiring download link** for them; reject types and sizes outside the limits. Consumers keep the references. When Haven is down, consumers show pages without public files and private files cannot be opened until it returns. | Upload and public read of an image, upload of a private file and its signed, expiring link. | New (Prince's local file storage on Silo exists today in its Compose file; Haven is not yet a service) | A phase before the Prince build (number set by the roadmap follow-up) |

## Decisions

Only the PO's decisions are listed. Dates are when the PO said them; the wording is the PO's or a close paraphrase.

**2026-11-30**

1. **Decision rules.** The design is led by the PO; the PO gives the idea, the showcase, how it works and the requirements; only the PO's words are decisions (recorded on #157).
2. **Database per service, chosen for the service.** The code-first EF Core migrations only rule was written when Prince would be a monorepo, so it can be dropped and each service can have the database that performs best. One database per service and no service reading another's database stay. The engine of each service is recorded in that service's design. (Rewriting the rule in the tracked documents is #159.)
3. **Sales database is Postgres.** On the idea of MongoDB for a sales service: "it was an idea, we can have mongo where it makes sense." So Prince's store is Postgres; another engine is used where it makes sense.
4. **The idea and how it works.** Prince lets people manage and sell digital products: producer accounts, products and offers (an offer lists a price linked to a product, and a product can have several active offers with different prices), balances and withdrawal requests, and a separate member area later. A user signs up with a form or social login and can immediately create a product (name and image) and an offer (a "from" price and a real price, like a discount); the product and offer are reached through a checkout, with a stub linked to an offer instead of a product id and offer id; the link is published on Instagram, YouTube or elsewhere; the buyer fills a small form (name, email, CPF) and chooses a payment method enabled in the offer, entering card details for a card payment; a payment gateway processes the payment, and once approved the buyer is granted access to the product.
5. **v0.1 cut.** "Withdrawals can be on v0.2, we can have that later, no biggie."
6. **Buyer identity.** "We should create a Masquerade account with prefilled data and a random, one-time password sent by email." The emailed password was replaced on 2026-12-01 by decisions 17 and 18.
7. **Payment methods.** Pix and card first, boleto later: "agreed."
8. **Gateway.** A real sandbox behind Vitae and a fake gateway only for tests, "as long as those are free." Superseded in part by decision 31 (several gateways).
9. **Upsell funnel (raised).** "We will also need to think about an upsell funnel, where buying an offer leads the buyer to another one, if set up by the producer." Moved to v0.2 (decision 19).
10. **Order lifecycle.** "Payment gateways usually hold money for d+15 or d+30 in case of credit card payments and d+7 usually on pix payments, those depend on the gateway the payment went through. So I think it makes sense to match the order lifecycle: pending, paid (approved), canceled, refunded, denied and chargeback. Also full refunds only."
11. **Delivery in v0.1.** A confirmation page plus an email, the member area next: "agreed."
12. **Main offer and fallback.** "A product will have a main offer, and in case that offer gets inactivated or deleted, we will try to find the next (ordered by newest) active offer."
13. **Generic checkout (direction).** "Checkout can be a generic checkout, that can work for multiple products on the platform I think, not only Prince."
14. **Fees (direction).** "We can check in the payment gateways if there's interest in credit card payments and if we can keep that for us, and have a small fee over Pix and boleto." Made concrete by decisions 29 and 33.

**2026-12-01**

15. **Boleto to v0.2, fees configurable.** "Boleto can go on v0.2, we should have a configurable fee through db settings anyway, so adding or updating a fee should be fast and easy."
16. **Fee shape.** "Industry-wise there's a flat fee on boleto and Pix, plus a small percentage of the value."
17. **Buyer credential.** "We can then have an empty password, and when the buyer logs in we need him to set a new password as a first step, or have him login through socials."
18. **Buyer activation.** "Inputting an email would not grant access, unless it's from an email sent by our platform, in which case the sign up page would have a parameter, such as a guid, as an activation token." Details agreed ("agreed, that's exactly what I was thinking"): a random value of at least 128 bits from a CSPRNG, stored hashed, single use, about 24 hours, served on Masquerade's own activation page, with a neutral resend.
19. **Upsell funnel.** "The funnel can go to v0.2." The PO moved the whole upsell row, one-click purchases included, to v0.2 on 2026-11-30.
20. **Link and offer changes.** "The buyer will get a stub to a given offer; if that offer is no longer available we look for another offer under the same product. If an offer changes mid checkout, we return a custom message stating that something went wrong and the user needs to refill his payment information (CPF and card)." The refilled form shows the current price before paying again ("Price changed: agreed").
21. **Checkout inside Prince's boundary.** The generic checkout is built inside Prince's boundary and extracted when a second product needs it: "okay, agreed."
22. **Frontends.** One stack per app, with server-side rendering where relevant. "Let's go with Razor for Masquerade and Angular for the back office." Vue and React both stay. The PO accepted the default of Vue for the producer app and React with server-side rendering for the checkout (2026-12-01); the Angular back office is v0.2.
23. **Card capture.** "On hosted fields, yes let's go with that": gateway-hosted card fields, so card numbers never reach Prince.
24. **Sale record.** "On a sale, we should indeed store the order price and the amount paid, as well as the split rates."
25. **Disputes and negative balance.** The dispute flag is agreed ("yes it can also be under dispute"). A negative balance is carried forward, withdrawals are blocked while the balance is negative or an order is disputed, and a rolling reserve is part of it. The reserve's size is decided in v0.2.
26. **Producer score, later.** "In a later version, maybe v0.3, we rate each producer from 0 to 100, and we can apply lower rates for the high rating producers, and everyone would start with a rate of 50. Going for a while without problems such as chargebacks and refunds will raise their score, and having legitimate sales will also raise their score."
27. **Showcase ranking.** "I'd say we order them 6, 1, 3, 2, 5 and 4": product thinking, distributed systems, security, the payments domain, DevOps and the supply chain, several stacks.
28. **Price display.** "The checkout for Prince should display the two prices in a 'sale' way: from (dashed) R$ x for (bolded) R$ y." The PO asked whether this is standard practice in the industry; it is. PO decision: "the producer should be held responsible for that, as we only provide means for them to sell their product", so the producer terms make the producer responsible for a genuine "from" price.
29. **CPF.** "Always CPF, imagine we need to issue invoices."
30. **Card interest.** "We should keep interest from credit card, only on gateways that splits are allowed."
31. **Several gateways.** "I was thinking on having multiple gateways, deciding which one to use on the fly, so for instance a better producer would have lower rates in the gateway, faster withdrawal, and in case a gateway is down we can retry in another one." The PO agreed the design after a review of the design: "Multiple gateways: agreed". The ten points of that review, each agreed by the PO, are the decisions below.
    1. Payment attempts are rows in Vitae with one live attempt and at most one winner per order, enforced in the database, an idempotency key per attempt, and the winning gateway and its rates copied to the order at approval.
    2. Card failover only on a proven no-charge, never on a decline or a timeout (a timeout is "unknown" and reconciled).
    3. A card session is chosen when the checkout opens, with a content security policy per gateway; the buyer retypes the card with clear copy; if the total changes the checkout re-quotes and the buyer reconfirms.
    4. Pix fails over only before the QR code is shown; a late payment on an old QR code is refunded automatically with an alert.
    5. Prince routes only to gateways where the producer is onboarded ("yes, but can't we handle producer onboarding?": see decision 32).
    6. Refunds and chargebacks go to the gateway that charged, queued if it is down ("absolutely").
    7. Vitae gets an ordered gateway list from Prince, capability flags per adapter, a passive circuit breaker and an audit of the list and the failover reasons: "Vitae should not care about anything other than executing the payment."
    8. The ledger has a clearing account per gateway, separate entries for gateway cost, platform fee and interest margin, a settlements table per attempt, and a daily reconciliation per gateway: "agreed with that design, that's robust."
    9. The gateway choice waits for a spike on Mercado Pago, Asaas and Pagar.me, with at least one more gateway in mind; "we need that ready for the next sprint" (#160). v0.1 needs two sandbox gateways.
    10. Faster withdrawals (v0.2 or later): "upfront payment only with producers with long standing score."
32. **Producer onboarding.** Before the first sale: payout and KYC data in Masquerade, a Vitae "register payee" per gateway keeping only recipient ids and status, KYC asynchronous, an offer can take payments once one gateway accepts: "Producer onboarding: yes that works." The producer's CPF is needed in v0.1.
33. **Fees and settings.** "Agreed, maybe also a fixed % on the credit card, if that's industry standard": card is a percentage plus a flat fee per sale plus the kept interest; Pix is a flat fee plus a percentage. Prince gets a **settings table** in key/value form (typed, validated, changes audited, defaults seeded at deploy) that holds the fees, the refund window (default 7 days, accepted by the PO) and the Pix QR expiry; each service may have its own, as the PO agreed.
34. **Pix expiry.** "The Pix QR code should be valid for as long as the gateway makes it, if we can adjust that in our settings, default to 30 minutes with a reconciliation job."
35. **Access after refund or chargeback.** "Yes, remove access in both cases, but the Masquerade account should still be active."
36. **Refunds in v0.1.** Requested by the producer or an admin ("agreed with that scope").
37. **Harpy in v0.1.** Prince writes ledger entries and shows a read-only balance ("agreed").
38. **Reserve.** Its size is decided in v0.2 ("yes"). A negative balance is carried forward against future sales ("yes").
39. **Activation email.** "Masquerade through Herald, identifying which app requested the account creation, we may have multiple apps doing that in the future."
40. **Existing account.** The order is linked to the account and the response is neutral ("yes").
41. **What the buyer receives.** v0.1 sells ebooks (a file in Haven, delivered through a signed, expiring link) and access to a course on a vetted external video platform: a link the producer provides (for example an unlisted video), delivered after payment, with the leak risk accepted and written down. Courses in our member area and external member areas notified by webhook come in v0.3. The PO adopted this phrasing: "have it phrased your way because you described exactly what i thought but couldn't express."
42. **Webhook hardening.** Agreed: a path and secret per gateway, a timestamp window, event ids namespaced by gateway, the event's gateway must match the attempt's and the payment id must be known, the status re-fetched from the gateway, and the amount and currency checked.
43. **Checkout link.** "A checkout link should not be guessable": an opaque slug of at least 64 bits.
44. **Upsell and the order.** The order carries a nullable parent-order link now ("yes").
45. **Phases.** Vitae and Haven get phases before the Prince build. "Everything past Prince should not have a number in the roadmap yet, let's have that as a to-do." The roadmap update is a follow-up docs ticket.
46. **Doc length.** "It's ok the design doc is long."
47. **Where the rules sit** (the PO confirmed the placements, "confirmations and defaults OK"):
    1. A new buyer account gets two emails: the activation email, sent by Masquerade through Herald, and the purchase email, sent by Prince.
    2. The gateway order is a Prince setting in v0.1; routing by producer score comes in v0.3.
    3. The ebook link is issued fresh at each access, never stored.
    4. Payout data passes through the BFF in flight and is not stored there; Masquerade owns it.
    5. A negative balance is carried forward against future sales.
    6. Each service has its own settings table (key/value), as in decision 33.
48. **Producer-facing and buyer-facing details.**
    1. The "from" price reads "De ~~R$ x~~ por **R$ y**" (the "from" price struck through), with no extra label.
    2. An admin requests a refund in v0.1 through a protected admin API endpoint (Masquerade admin role); there is no UI until the back office in v0.2.
    3. A card order pending for extra authentication (3-D Secure) waits as long as the Pix QR setting (default 30 minutes), then is `canceled`.
    4. The store name is Prince brand data; the legal name is in Masquerade.
    5. There is no per-product link in v0.1; the stub is per offer.
    6. The retype message after a card failover shows the new instalment terms.
    7. The gateway order is fixed in v0.1; per producer, by score, in v0.3.
49. **Public routes.** "Yes, we will need an anonymous route for buyers, they won't have an account until after the purchase has gone through." A written exception to `Docs/platform-design.md` section 20: Keeper holds an allowlist of public routes (the anonymous checkout) and gateway webhooks are authenticated by their signature. The platform-design text is updated in the follow-up docs ticket.
50. **Activation and Google.** The activation page sets a password or a passkey only (no Google there). The buyer links Google afterwards from the account settings while signed in, which meets section 7.2; the email provider the buyer uses makes no difference.

## Open questions

Only what is still undecided; the others were answered on 2026-12-01 (decisions 47 to 50). Each is parked with a reason, as #158-AC5.2 requires.

1. **Which payment gateways?** Parked: the answer needs hands-on findings from real sandboxes, which are the work of spike #160 (Sprint 2, one day). Answered in the spike's report, before Vitae's design phase. The PO decided several gateways (two sandboxes in v0.1) and the candidates: Mercado Pago, Asaas and Pagar.me plus a fourth in mind. The spike answers, per gateway: a free test mode, Pix and card, hosted fields, webhooks, refunds, splits (for the kept interest), payee registration and KYC, whether a Pix QR code can be cancelled, whether card tokens can be reused (for one-click in v0.2), and which decline codes are technical rather than the card's. **If the spike finds no two gateways with hosted fields, payee registration and splits:** F5, F6 and F11 change, and the spike's report proposes how, for example: a gateway without hosted fields offers Pix only (F6 off for it); one without splits keeps no instalment interest (already stated); one without payee registration needs a manual onboarding step in F11; with only one usable gateway v0.1 ships with that gateway plus the fake one, and failover is tested against the fake only. The PO decides, and a change after the approval is a new `Design approved:` comment (#158-AC5.3).
2. **Reserve size and duration.** Parked: the reserve only matters once withdrawals exist, which is v0.2. Answered in the v0.2 design.

**Follow-ups (not part of this document):**

- A docs ticket, once this design is approved: update `ROADMAP.md` (phases for Vitae and Haven before the Prince build, everything after unnumbered as a to-do list; Phase 1 still lists "a withdrawal" as a flow, and withdrawals moved to v0.2); update `Docs/platform-design.md`: section 20 (the public-route allowlist and signed webhooks, decision 49), and sections 5.2 and 12, which still tie CPF to withdrawals although CPF is collected in v0.1 (invoices, payee registration).
- #159, the database rule.
- The credit risk of faster withdrawals (the platform fronts money before settlement): not undecided for v0.1, because faster withdrawals are v0.2 or later (decision 31.10); it needs its own decision before that is built.
- One-click purchases (v0.2) need the gateways' reusable-token support: asked by spike #160, decided in v0.2.
