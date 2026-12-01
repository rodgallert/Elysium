# Prince v0.1 design

**Status: draft.** Not approved; the approval is the PO's comment on #158 (`Docs/workflow.md`, "Specs and tests"). Phase 1 of `ROADMAP.md`, filed under #157. The rules for this document are in `Docs/workflow.md`, "Product-first design": it states what Prince v0.1 is, the flows that decide what the shared services must offer, and the list of services with what Prince expects from each. Each service is then designed against this list (Phases 2 to 4) and Prince is built last (Phase 5).

Prince is an app where people manage and sell digital products. A **producer** (the seller, for example a digital influencer) signs up, creates a **product** (name and image) and one or more **offers** for it, and publishes a checkout link. A **buyer** opens the link, fills a short form, pays, and gets access to what they bought.

Vocabulary used below:

- **Offer:** a price linked to a product. A product can have several active offers with different prices, and has one **main offer**. An offer carries a price and, optionally, a "from" (reference) price shown next to it like a discount.
- **Stub:** the short opaque link that points at one offer. The producer publishes it (Instagram, YouTube, anywhere); the checkout resolves it.
- **Order:** one buyer's attempt to buy one offer. Its states are `pending`, `paid`, `canceled`, `refunded`, `denied` and `chargeback`, plus a **dispute flag** that can be set while the order is paid.
- **Prince BFF:** Prince's backend-for-frontend. Every Prince-specific rule (offers, prices, fees, access grants, the producer score) lives here, never in a shared service (`Docs/workflow.md`, "Generic services, product rules in the product's BFF").
- **Checkout:** built inside Prince's boundary behind a generic "payable" contract (an opaque amount, currency, allowed payment methods, reference and return address; no products, offers or upsells), and extracted into a shared service when a second product needs it (PO decision, 2026-12-01; see `Decisions`). It is not listed as a shared service.

## Scope

**v0.1 goes from a producer signing up to the first paid sale, the buyer's access grant and the delivery.** In order: a producer signs up, creates a product and an offer, publishes the offer's stub; a buyer opens it, pays by **Pix or card** (card fields hosted by the payment gateway), the order becomes paid, access to the product is granted, the buyer's Masquerade account is created with prefilled data and no password, and the buyer gets a confirmation page and an email with an activation link. Refunds (full only) and chargebacks are part of v0.1 because they reverse a paid order.

**Delivery in v0.1** is the confirmation page plus the email. There is no member area yet.

**Moved out of v0.1** (PO decisions, see `Decisions`):

| Item | Version |
|---|---|
| Withdrawals (a producer asking for a payout) | v0.2 |
| Boleto | v0.2 |
| The upsell funnel (buying an offer leads the buyer to another offer set up by the producer) and one-click purchases | v0.2 |
| The producer score (0 to 100, with lower rates for high-rated producers) | v0.3 |
| The member area (the separate app where buyers open what they bought, such as a course) | later, not planned yet |

**Why this cut.** The PO ranked what someone looking at Elysium should come away believing the PO can do: 1. product thinking, 2. distributed systems, 3. security, 4. the payments domain, 5. DevOps and the supply chain, 6. several stacks (PO decision, 2026-12-01). A v0.1 that is one complete, coherent path from sign-up to a delivered sale shows product thinking first; the same path crosses several services over messages (distributed systems) and carries the account and token rules (security). Withdrawals, boleto, the funnel and the score are payments depth that the ranking places below that; each would add a second product on top of the first (withdrawals are a product of their own), so they wait.

**Frontends** (PO decisions, 2026-12-01): Vue and React both stay. Each app is built in one stack (not the same app twice), with server-side rendering where it is relevant. Producer app and checkout are Vue or React (which app in which stack is open, see `Open questions`). The back office is Angular. Masquerade's screens are Razor Pages.

**What Prince is not** in v0.1: it holds no card data and no personal data (see `Data owned by Prince`), it is not a payment facilitator design (the platform's legal role in a sale is out of this document), and it does not decide any shared service's internals.

## Data owned by Prince

Each kind of data has exactly one owner. Prince's own database is Postgres (PO decision; `Decisions`) and holds **no personal data**: no names, emails, CPF, phone numbers or addresses of buyers or producers. Anything Prince needs to show about a person it reads through Masquerade's API, with a short cache at most (`Docs/platform-design.md`, section 5.3); the cache names Masquerade as its source and expires, and nothing is persisted from it. Deleting a person's personal data is Masquerade's job and leaves no copy in Prince.

| Data | Owner | Notes |
|---|---|---|
| Login methods, passwords, sessions, activation tokens | Masquerade | Never visible to Prince. |
| Producer personal data: name, email, CPF, and the rest of the profile data | Masquerade | Read by Prince through Masquerade's API with the user's token or Prince's client token (token audience: Masquerade's API). Never stored in Prince. |
| Buyer personal data: name, email, CPF | Masquerade | Created at purchase through Masquerade's API with prefilled data and no password (F7). CPF passes through checkout in flight to Masquerade and is not stored by Prince. Never logged. |
| Which products an account has activated | Masquerade | Per `Docs/platform-design.md`, section 5. |
| Producer profile that is not personal data (store name shown on checkout, settings) | Prince's database | Where a store name counts as personal data it moves to Masquerade; to be settled in Masquerade's design (see `Open questions`). |
| Products (name, description, reference to the image) | Prince's database | The product image file is owned by Haven; Prince keeps its opaque reference. |
| Offers: price, reference price, enabled payment methods, order of creation, active or inactive, stub | Prince's database | Offers are **deactivated, never hard-deleted**. The product's main offer is a reference that may point at an inactive offer. |
| Orders: buyer account id, offer id, **offer snapshot** (price, reference price, methods, fee terms at the time), **order price**, **amount paid**, **split rates** applied, state, dispute flag, gateway payment reference | Prince's database | The buyer is an opaque Masquerade account id; no personal data. |
| Access grants (which account may use which product) | Prince's database | A Prince rule, kept in the BFF. |
| Fee settings (flat part and percentage per payment method) | Prince's database | Configurable in the database so that adding or changing a fee is fast and easy (PO decision). Orders store the rates they were charged. |
| Gateway payment records, raw gateway events and their event ids, saved-card tokens (later) | Vitae | Prince keeps only the payment reference. |
| Card numbers and CVV | The payment gateway | Never reach Prince, Vitae or Elysium (hosted fields, F6). |
| Balances, ledger entries and holds | Harpy | Ids and labels only, no personal data. The ledger's accounts are opaque references. |
| Email messages sent and their delivery status | Herald | Recipient address comes from Masquerade at send time. |
| Product image files | Haven | Prince stores the opaque file reference. |
| Withdrawal requests and payout details | Not in v0.1 | v0.2. |

**Order states** are the order's own (PO decision): `pending`, `paid`, `canceled`, `refunded`, `denied`, `chargeback`, with a dispute flag. Money states (what is held and what is available) belong to Harpy, not to the order. Allowed transitions: `pending` to `paid`, `canceled` or `denied`; `paid` to `refunded` or `chargeback`; no other. A message that would move an order backwards or sideways is ignored (F5 to F10).

## Main flows

Conventions for every flow:

- **Prince BFF** is Prince's own backend and is not a shared service; steps that only it performs say so. Frontends reach every API through **Keeper**, which checks the token; every service validates the token itself again (`Docs/platform-design.md`, section 20). No flow skips authentication, and no flow reads another service's database.
- **Access:** each flow that reads or writes personal data does so through Masquerade's API and names the token it needs. The Prince BFF uses the signed-in person's token where there is one, and its own service (client-credentials) token for the steps that run without a person (buyer account creation, webhook handling). The audience is the called service's API.
- **Service down or slow:** each flow says what Prince does. A step never marks money as moved without a confirmed answer.
- **Idempotency:** each flow that moves money or creates a record says which service enforces "a repeated request has one effect".
- **Account states** used below: *none* (no account for that email), *created, not activated* (created at purchase, no password yet), *activated for another product* (an Elysium account that has not activated Prince), *activated for Prince*, *signed out* (any account with no session).

### F1. Producer sign-up (form or social)

1. The visitor opens Prince's producer app, which sends them to Masquerade's sign-up screen (Masquerade).
2. The visitor signs up with the form (email and password) or with Google (Masquerade).
3. Masquerade shows the Prince activation screen: which data Prince will receive, and a form for only the required fields still missing (Masquerade).
4. Masquerade records the activation and returns tokens to the producer app (Masquerade).
5. The Prince BFF creates the producer's profile on first call (Prince BFF; no shared service).

Failure paths: Masquerade unreachable or slow, the producer app shows "sign-up isn't available right now, try again" and creates nothing; the BFF creates the profile only from a valid token. A failed Google sign-in returns to the sign-up screen with a neutral message. A closed browser between steps 2 and 4 leaves a Masquerade account without a Prince activation, which is the state *activated for another product* and is resumed at step 3 by F2.

Idempotency: creating an account and recording an activation are enforced by Masquerade (one account per email, one activation per account and product); the profile creation is enforced by the BFF (one profile per account id, repeated first call returns the same profile).

Result per account state: *none*: sign-up proceeds; *activated for another product*: skips steps 2, goes to step 3 (one account across products); *activated for Prince*: the visitor is signed in instead (F2); *created, not activated* (a buyer who is also becoming a producer): the person completes F8 first, then activates Prince; *signed out*: the visitor signs in (F2).

### F2. Producer sign-in

1. The producer app starts the OIDC sign-in at Masquerade (Masquerade).
2. The person signs in with password, Google or passkey (Masquerade).
3. If the account has not activated Prince, Masquerade runs the activation screen (F1, step 3), otherwise it returns tokens (Masquerade).
4. The producer app calls the BFF with the token through Keeper (Keeper); the BFF validates it and reads the display name through Masquerade's API (Masquerade, token audience: Masquerade's API).

Failure paths: Masquerade unreachable: the producer app shows a "cannot sign in right now" page and keeps no session; already signed-in people keep working until their token expires, and calls that need a token check fail closed. A revoked session is refused by Keeper and by the BFF itself. Keeper unreachable: the app shows the same unavailable page.

Idempotency: n/a: sign-in creates no money or record in Prince.

Result per account state: *none*: sent to sign-up (F1); *created, not activated*: Masquerade requires the first-login step (F8: set a password or use a social login); *activated for another product*: activation screen (F1, step 3); *activated for Prince*: signed in; *signed out*: sign-in screen.

### F3. Create a product and an offer, with a main offer

1. The producer (signed in, F2) creates a product with a name; the BFF stores it (Prince BFF).
2. The producer uploads the product image; the app uploads to Haven with an upload permission issued through the BFF, and the BFF stores Haven's opaque file reference (Haven).
3. The producer creates an offer: a price, an optional reference ("from") price, and the payment methods to enable (Pix, card). The BFF validates the rules (price above zero, reference price not below the price) and stores the offer with a new opaque stub (Prince BFF).
4. The first active offer of a product becomes its main offer; the producer can change it (Prince BFF).
5. The producer deactivates an offer: it is marked inactive, never deleted. If it was the main offer, the BFF shows which active offer takes over (the newest one) and the producer confirms (Prince BFF).
6. The producer copies the stub's checkout link to publish it (Prince BFF).

Failure paths: Haven unreachable or the upload rejected (wrong type or size): the product is saved without an image and shows "image not uploaded", and the producer retries; the product is never blocked on the image. BFF unreachable: the app shows the error and nothing is created.

Idempotency: creating a product or an offer from a retried request has one effect, enforced by the BFF with a client-supplied request key on each create; Haven enforces one file per upload.

Result per account state: only *activated for Prince* may create products; *activated for another product* is sent to activation (F1, step 3); *signed out* is sent to sign-in; a buyer account (*created, not activated*) is not a producer and has no producer pages. No personal data is read or written in this flow.

### F4. Open the checkout through an offer stub

1. The buyer opens the offer's stub link, served by the checkout (inside Prince's boundary). Opening a link needs no sign-in.
2. The checkout asks the BFF to resolve the stub (Prince BFF). The BFF returns the offer's price, reference price, enabled methods and product name and image reference, as an opaque payable plus display data.
3. If the offer is inactive, the BFF looks for another active offer under the same product, newest first, and resolves to it (PO decision). If none is active, the checkout shows "not available right now".
4. The checkout loads the product image from Haven's public address (Haven).
5. The buyer fills the form: name, email and CPF (see `Open questions` on when CPF is asked) and chooses a payment method enabled in the offer.

Failure paths: an unknown, malformed or disabled stub returns the same neutral "not found" page as any other missing stub, so that stubs cannot be enumerated. The BFF unreachable: the checkout shows a try-again page and no form. Haven unreachable: the page opens without the image.

Idempotency: n/a: reading a stub changes nothing.

Result per account state: none applies yet; the buyer is not known until submit. A person who is already signed in on Masquerade is not asked to sign in; this does not change the form (an open question lists whether their data is prefilled).

### F5. Submit the checkout and pay with Pix

1. The buyer submits the form. The checkout sends the BFF the stub, the buyer's data and the price the buyer saw (Prince BFF).
2. The BFF resolves the offer again. If the offer has changed since the buyer opened the page (price, methods or active state), the BFF refuses with a "conflict" answer, and the checkout shows the custom message (PO decision): something went wrong, and the buyer needs to fill in their payment information again (CPF and card). No order is created.
3. The BFF creates the order in `pending`, in one transaction with its outbox message, storing the offer snapshot, the order price and the split rates (Prince BFF).
4. The BFF asks Vitae to create a Pix payment for the order's amount with the order id as the idempotency key (Vitae). Vitae creates it at the payment gateway and returns the Pix code and QR image.
5. The checkout shows the Pix code and waits for the result (the page polls the BFF for the order state).
6. The buyer pays in their bank app. The gateway sends a webhook; Vitae verifies its authenticity, deduplicates it by the gateway's event id, and publishes a "payment approved" message with the payment reference (Vitae).
7. The BFF handles the message in F7. If the Pix is not paid in time, Vitae publishes "payment expired" and the BFF moves the order `pending` to `canceled`.

Failure paths: Vitae down or slow at step 4: the checkout shows "we couldn't create the payment, try again"; the order stays `pending` with no payment reference and is `canceled` after the unpaid time passes (the time is open). The gateway returns a decline or an error: the order goes to `denied` and the buyer can start a new attempt, which is a new order. A webhook that never arrives: see `Open questions` (reconciliation); a pending Pix never marks the order paid on its own. A webhook for an amount or currency that doesn't match the order is refused by the BFF and flagged for a person to look at.

Idempotency: the same checkout submitted twice (double click, retry) creates one order, enforced by the BFF with a unique key per submit; the same order creates one Pix payment, enforced by Vitae with the order id as the idempotency key; a repeated webhook has one effect, enforced by Vitae with the gateway's event id and, again, by the BFF, which moves an order forward only (an approved payment for an order already `paid` changes nothing).

Personal data: the buyer's name, email and CPF are sent to Masquerade (F7) and, as far as the gateway requires them for the payer (CPF), to Vitae and the gateway for that payment only. They are never written into Prince's database or logs.

Result per account state: *none*: proceeds; an email that already belongs to an account (*created, not activated*, *activated for another product*, *activated for Prince*): the order is created the same way and the buyer's account is reused in F7, with no sign of the account's existence shown on the checkout page; *signed out*: nothing changes, because paying needs no sign-in.

### F6. Pay with card (gateway-hosted fields)

1. The buyer submits the form with Card chosen. Steps 1 to 3 are the same as F5 (Prince BFF).
2. The card number, expiry and CVV are typed into fields rendered by the payment gateway (**hosted fields**, PO decision), inside the checkout page. They never touch Prince's or Elysium's servers or JavaScript.
3. The gateway's script returns a one-time **card token** to the checkout (gateway; the browser talks to the gateway directly).
4. The checkout sends the token to the BFF, which asks Vitae to charge the order's amount with the token, with the order id as the idempotency key (Vitae). The number of instalments, if any, follows the open question on instalments.
5. The gateway answers: approved, denied, or needs extra authentication (3-D Secure). Vitae returns the immediate answer. A denial moves the order `pending` to `denied`, an approval is confirmed by the webhook and handled in F7.
6. The gateway's webhook reaches Vitae, which verifies, deduplicates and publishes the "payment approved" message (Vitae), as in F5, step 6.

Failure paths: the gateway's field script fails to load: the checkout shows "card payment is not available right now, try Pix" (the card option is hidden when the script is down). A declined or invalid card: the checkout stays on the form with the card fields cleared and the message from the gateway, mapped to a neutral text. The offer changed mid-checkout: same as F5, step 2, including the message to fill in CPF and card again. Vitae down or slow after the token was created: the charge is not made, the buyer sees "try again", and the token is single use so the buyer retypes the card. A token that is charged once and the response lost: the retry with the same order id returns the same result (idempotency in Vitae).

Idempotency: same as F5 (BFF one order per submit, Vitae one charge per order id, one effect per webhook event id). Money is never charged twice for one order.

Result per account state: same as F5.

### F7. Payment approved: paid order, access grant, buyer account, email

1. The BFF receives "payment approved" for an order, checks that the amount and currency match the order's snapshot, and moves `pending` to `paid` in one transaction with the access grant, the amount paid and its outbox messages (Prince BFF). A message for an order already `paid` stops here (no second effect).
2. The BFF asks Masquerade to find or create the buyer's account with prefilled data (name, email, CPF) and **no password**, using its service token (Masquerade, token audience: Masquerade's API). Masquerade returns the account id; for an account that already exists it returns the existing id without changing it and without telling the caller whether it was new.
3. The BFF attaches the access grant to that account id (Prince BFF).
4. The BFF asks Masquerade to issue an **activation token** for the account, and asks Herald to send the buyer the email with the activation link (Masquerade, Herald). Who calls whom for the email is open (see `Open questions`).
5. The BFF records the sale's money movements in Harpy: the producer's share as held, the platform fee, and the split rates and amounts from the order (Harpy, token audience: Harpy's API, idempotency key: the payment reference). Whether v0.1 writes to Harpy or only keeps the order's amounts is open.
6. The checkout page, polling the order state, shows the confirmation page: what was bought, that an email with an access link has been sent, and nothing about whether the account was new.

Failure paths: the amount does not match: the BFF does not mark it `paid`, flags the order for a person, and no access is granted. Masquerade down or slow at step 2: the order is `paid` and the grant exists, but the buyer account is not yet linked; the BFF keeps a retry task and repeats steps 2 to 4 with backoff; the confirmation page says the email may take a few minutes. Herald down: the email is queued with the outbox message and sent later; the buyer can request a new link (F8). Harpy down: the order is `paid` and the money entries are retried from the outbox (a paid order must never be un-paid for a ledger outage).

Idempotency: a repeated "payment approved" for one order has one effect, enforced by the BFF (state machine plus a unique grant per order); creating the account is enforced by Masquerade (one account per email, repeated call returns the same id); the ledger write carries an idempotency key and is enforced by Harpy; the email is sent once per message id, enforced by Herald, and the activation token is single use (F8).

Personal data: name, email and CPF go to Masquerade only, through its API. The BFF stores only the account id.

Result per account state: *none*: account created with no password, activation email sent; *created, not activated* (a second purchase before activating): the same account is reused, a new activation email is sent, the previous link keeps working until used or expired; *activated for another product*: the account is reused; the email says the purchase is attached and the buyer signs in as usual (Masquerade shows the Prince activation screen); *activated for Prince*: the account is reused and the grant appears for the next sign-in, with an email that links to sign-in (no activation token is needed); *signed out*: nothing changes, because the grant is on the account.

### F8. Buyer activation and first login

The activation link is the only way to prove email ownership; typing an email into a sign-in or sign-up screen never grants access (PO decision).

1. The buyer clicks the activation link in the email, which opens Masquerade's own activation page with the activation token as a parameter (Masquerade).
2. Masquerade checks the token: it must exist (found by hash), not be used, and not be expired (Masquerade).
3. If valid, Masquerade marks the email as verified, consumes the token, and asks the buyer to set a password or sign in with Google (Masquerade). The password is the buyer's first and only credential; there is no emailed password.
4. Masquerade runs the Prince activation screen for the fields still missing, and returns the buyer to Prince (Masquerade).
5. The buyer's session reaches Prince through Keeper; the BFF shows what the account has access to (the purchased products and their confirmation) (Keeper, Prince BFF).

Failure paths: an expired, used or unknown token shows the same neutral page with "request a new link", which accepts an email and always answers "if there is something to activate, we have sent an email", whatever the email is (no account enumeration). A new link replaces the earlier one for that account. Masquerade unreachable: the activation page is unavailable and the link works again later, the token is not consumed until step 3 completes. Google sign-in with a different email than the account's: not accepted as proof for this account; the buyer is told to use the link's email.

Idempotency: consuming the token and setting the first password happen together and once, enforced by Masquerade (single use); a second click on a consumed link shows the neutral page.

Result per account state: *created, not activated*: the flow above; *activated for Prince* or *activated for another product* (the buyer already had an account): the link is not issued (F7); a person who already has a password simply signs in (F2); *signed out*: the activation page needs no session, since the token is the proof.

Token rules (PO decision): a random value of at least 128 bits from a CSPRNG, stored only as a hash, single use, valid for about 24 hours, served on Masquerade's own activation page, and a neutral resend response. Exact lifetimes belong to Masquerade's design (Phase 2).

### F9. Full refund

1. A refund is requested for a paid order (who may request it, and when, is open). The BFF checks the order is `paid` and not already refunded (Prince BFF).
2. The BFF asks Vitae to refund the full amount of the order's payment with the order id plus "refund" as the idempotency key (Vitae). Partial refunds do not exist (PO decision).
3. The gateway confirms by webhook; Vitae verifies, deduplicates and publishes "payment refunded".
4. The BFF moves the order `paid` to `refunded`, and revokes the access grant, in one transaction with its outbox messages (Prince BFF). Whether the grant is revoked is open.
5. The BFF asks Harpy to reverse the sale's entries (Harpy, idempotency key: the refund reference).
6. The BFF asks Herald to send the buyer a refund email (Herald).

Failure paths: Vitae down: the order stays `paid`, the requester sees "refund couldn't be started", and nothing is changed. The gateway refuses the refund (for example outside the gateway's own window): the order stays `paid` and the reason is shown to the requester. A refund webhook for an order that is not `paid`: ignored and flagged if the state is `canceled`, `denied` or `pending`. Harpy down at step 5: the refund is recorded, the reversal is retried from the outbox, and the order is `refunded` meanwhile.

Idempotency: one refund per order, enforced by the BFF (state machine) and by Vitae (idempotency key); one reversal per refund, enforced by Harpy.

Result per account state: the refund acts on the order, not on the buyer's account; it applies the same whether the buyer is *created, not activated*, *activated* or *signed out*. Personal data: n/a: only the buyer's account id is used; the email goes out through Herald with the address read from Masquerade at send time.

### F10. Chargeback or dispute

1. The gateway notifies Vitae of a dispute opened on a payment; Vitae verifies, deduplicates and publishes "payment disputed" (Vitae).
2. The BFF sets the **dispute flag** on the paid order (Prince BFF) and asks Harpy to place the order's amount on hold (Harpy, idempotency key: the dispute reference).
3. If the dispute is decided for the buyer, the gateway sends "chargeback"; Vitae publishes it. The BFF moves the order `paid` to `chargeback`, clears the flag, reverses the entries in Harpy, and revokes access (Prince BFF, Harpy). A chargeback can arrive after the money was released, and the producer's balance can go negative (see `Decisions`).
4. If the dispute is decided for the seller, Vitae publishes "dispute closed in our favour"; the BFF clears the flag and Harpy releases the hold; the order stays `paid`.

Failure paths: a dispute or chargeback for an order that is not `paid` is ignored and flagged. A chargeback that arrives before a dispute message sets the flag and the state at once (out-of-order messages move the state forward only). Harpy down: the order's state changes and the ledger writes retry from the outbox. A lost webhook: see reconciliation in `Open questions`.

Idempotency: one dispute flag and one state change per gateway event id, enforced by Vitae and again by the BFF; one hold and one reversal per reference, enforced by Harpy.

Result per account state: acts on the order, as in F9; no personal data is read. A producer whose balance is negative or whose order is disputed cannot withdraw (a v0.2 feature, PO decision), and the producer app shows the dispute flag on the order.

## Service list

Only shared services that a flow calls are listed. **Prince BFF** and the **checkout** are not shared services: the BFF holds Prince's rules, and the checkout is built inside Prince's boundary behind a generic "payable" contract and extracted when a second product needs it (PO decision). No service below may carry a product word or a Prince rule. "Phase" is the proposed phase in `ROADMAP.md`; the PO's approval of this list sets the order, and the later phases stay provisional until then.

| Service | Flows | Expectation from Prince | Minimum for v0.1 | Status | Phase |
|---|---|---|---|---|---|
| **Masquerade** (accounts) | F1, F2, F5, F7, F8 | Sign-up and sign-in (form, Google, passkey), product activation screens, tokens that Keeper and the BFF validate. A service-token endpoint to **find or create an account with prefilled personal data and no password**, idempotent by email, that never reveals whether the account already existed. **Activation tokens** (>= 128 bits, hashed, single use, about 24 hours) issued per account and an activation page that verifies the email, then asks the buyer to set a first password or use Google. A neutral "resend link" answer. It owns all personal data, including CPF, with verification status, and Prince reads it through its API (token audience: Masquerade's API). When Masquerade is down, Prince fails closed on sign-in and retries account creation later (F7); it never keeps personal data as a fallback. | Account create and read by service token; activation token and page; password and Google first login; Prince activation. | Changed (design exists in `Masquerade/Docs/design.md`; additions: passwordless account creation by a service, activation token flow, first login) | 2 |
| **Keeper** (gateway) | F1 to F10 (every call from a frontend) | One entry point for every API: validates signature, audience, expiry and the revocation check; routes the producer app, checkout and BFF. Prince expects an unauthenticated route only for the checkout's public reads (stub resolution, hosted checkout assets) and the gateway-facing webhook path, with rate limits on stub lookups. When Keeper is down the apps show an "unavailable" page; the BFF still validates every token it does receive. | Token and revocation check, routing, rate limit on public routes. | New (replaces Prince's nginx; Phase 3) | 3 |
| **Vitae** (payments) | F5, F6, F7, F9, F10 | A generic payment adapter over one real gateway: create a Pix payment and a card charge for an opaque amount and reference (idempotent by the caller's key); accept gateway-hosted card tokens, never raw card numbers; refund a payment in full; verify the gateway's webhooks, deduplicate by event id and publish "approved", "denied", "expired", "refunded", "disputed" and "chargeback" messages with the payment reference; keep the raw gateway records. It owns payment records and event ids; no product words. A fake gateway exists for tests only. When Vitae is down, Prince shows "try again" and moves no order to `paid`. | Pix and card (hosted fields) on one gateway sandbox, full refund, webhook verification and dedupe, dispute and chargeback messages. | New | Later (needs a phase before Prince's build; proposed to sit with the payments phases after Harpy) |
| **Harpy** (ledger) | F7, F9, F10 | A double-entry ledger of opaque accounts: record a movement of integer minor units with an idempotency key; place an amount on hold against an account and release it; reverse an entry. Ids and labels only, no personal data. Prince keeps the rules (what share, what fee, when a hold ends). When Harpy is down, Prince keeps the order's state and retries the ledger writes from its outbox; a ledger outage never un-pays an order. | Record a sale's entries, hold and release, reverse; balance read; no withdrawals (v0.2). Whether v0.1 writes to Harpy at all is open. | New | 4 |
| **Herald** (notifications) | F7, F8, F9 | Send an email from a template to a recipient address given by account id, resolved from Masquerade at send time, once per message id; report delivery status; no personal data kept beyond sending. Prince keeps the content rules (what the emails say). When Herald is down, messages wait in the outbox and are sent later; the buyer can request a new activation link. | Transactional email: activation link, purchase confirmation, refund notice. | New (basics are planned with Masquerade in Phase 2) | 2 for the basics; the rest with the build |
| **Haven** (files) | F3, F4 | Store a file under an opaque reference; accept an upload with a short-lived permission; serve a public read of an image by reference; reject types and sizes outside the limits. Prince keeps the reference. When Haven is down, products and checkout open without the image. | Upload and public read of one product image. | New (Prince's local file storage on Silo exists today in its Compose file; Haven is not yet a service) | Later (proposed with the other services after Harpy) |

## Decisions

Only the PO's decisions are listed. Dates are when the PO said them; the wording is the PO's or a close paraphrase.

**2026-11-30**

1. **Decision rules.** The design is led by the PO; the PO gives the idea, the showcase, how it works and the requirements; only the PO's words are decisions (recorded on #157).
2. **Database per service, chosen for the service.** "The code-first EF Core migrations only rule was written when Prince would be a monorepo; we can drop that rule and have a database that would perform better on each service." One database per service and no service reading another's database stay. The engine of each service is recorded in that service's design. (Rewriting the rule in the tracked documents is #159.)
3. **Sales database is Postgres.** On the idea of MongoDB for a sales service: "it was an idea, we can have mongo where it makes sense." So Prince's store is Postgres; another engine is used where it makes sense.
4. **The idea and how it works.** Prince lets people manage and sell digital products: producer accounts, products and offers (an offer lists a price linked to a product, and a product can have several active offers with different prices), balances and withdrawal requests, and a separate member area later. A user signs up with a form or social login and can immediately create a product (name and image) and an offer (a "from" price and a real price, like a discount); the product and offer are reached through a checkout, with a stub linked to an offer instead of a product id and offer id; the link is published on Instagram, YouTube or elsewhere; the buyer fills a small form (name, email, CPF) and chooses a payment method enabled in the offer, entering card details for a card payment; a payment gateway processes the payment, and once approved the buyer is granted access to the product.
5. **v0.1 cut.** "Withdrawals can be on v0.2, we can have that later, no biggie."
6. **Buyer identity.** "We should create a Masquerade account with prefilled data and a random, one-time password sent by email." The emailed password was replaced on 2026-12-01 by decisions 17 and 18.
7. **Payment methods.** Pix and card first, boleto later: "agreed."
8. **Gateway.** A real sandbox behind Vitae and a fake gateway only for tests, "as long as those are free." The choice of gateway is open.
9. **Upsell funnel (raised).** "We will also need to think about an upsell funnel, where buying an offer leads the buyer to another one, if set up by the producer." Moved to v0.2 (2026-12-01, below).
10. **Order lifecycle.** "Payment gateways usually hold money for d+15 or d+30 in case of credit card payments and d+7 usually on pix payments, those depend on the gateway the payment went through. So I think it makes sense to match the order lifecycle: pending, paid (approved), canceled, refunded, denied and chargeback. Also full refunds only."
11. **Delivery in v0.1.** A confirmation page plus an email, the member area next: "agreed."
12. **Main offer and fallback.** "A product will have a main offer, and in case that offer gets inactivated or deleted, we will try to find the next (ordered by newest) active offer."
13. **Generic checkout (direction).** "Checkout can be a generic checkout, that can work for multiple products on the platform I think, not only Prince."
14. **Fees (direction).** "We can check in the payment gateways if there's interest in credit card payments and if we can keep that for us, and have a small fee over Pix and boleto." (The check is per gateway; see `Open questions`.)

**2026-12-01**

15. **Boleto to v0.2, fees configurable.** "Boleto can go on v0.2, we should have a configurable fee through db settings anyway, so adding or updating a fee should be fast and easy."
16. **Fee shape.** "Industry-wise there's a flat fee on boleto and Pix, plus a small percentage of the value."
17. **Buyer credential.** "We can then have an empty password, and when the buyer logs in we need him to set a new password as a first step, or have him login through socials."
18. **Buyer activation.** "Inputting an email would not grant access, unless it's from an email sent by our platform, in which case the sign up page would have a parameter, such as a guid, as an activation token." Details agreed ("agreed, that's exactly what I was thinking"): a random value of at least 128 bits from a CSPRNG, stored hashed, single use, about 24 hours, served on Masquerade's own activation page, with a neutral resend.
19. **Upsell funnel.** "The funnel can go to v0.2." One-click purchases follow it.
20. **Link and offer changes.** "The buyer will get a stub to a given offer; if that offer is no longer available we look for another offer under the same product. If an offer changes mid checkout, we return a custom message stating that something went wrong and the user needs to refill his payment information (CPF and card)."
21. **Checkout inside Prince's boundary.** The generic checkout is built inside Prince's boundary and extracted when a second product needs it: "okay, agreed."
22. **Frontends.** "One stack per app, and let's remember SSR when relevant." Then: "let's go with Razor for Masquerade and Angular for the back office." Vue and React both stay (the question "can't we have two versions, Vue and React, and maybe Angular?").
23. **Card capture.** "On hosted fields, yes let's go with that": gateway-hosted card fields, so card numbers never reach Prince.
24. **Sale record.** "On a sale, we should indeed store the order price and the amount paid, as well as the split rates."
25. **Disputes and negative balance.** The dispute flag is agreed ("yes it can also be under dispute"). On a balance that can go negative, the PO chose two of the proposed options: a negative balance is carried forward, and withdrawals are blocked while the balance is negative or an order is disputed; and a rolling reserve is part of it. (See `Open questions` for the reserve's size.)
26. **Producer score, later.** "In a later version, maybe v0.3, we rate each producer from 0 to 100, and we can apply lower rates for the high rating producers, and everyone would start with a rate of 50. Going for a while without problems such as chargebacks and refunds will raise their score, and having legitimate sales will also raise their score."
27. **Showcase ranking.** "I'd say we order them 6, 1, 3, 2, 5 and 4": product thinking, distributed systems, security, the payments domain, DevOps and the supply chain, several stacks.

## Open questions

Each question has options. None is decided; the PO answers or parks each with a reason before the design is approved (#158-AC5.2).

1. **Is the "from" (reference) price shown, and is it labelled?** Options: (a) optional, shown with a label such as "reference price"; (b) optional and unlabelled; (c) not in v0.1. A producer-invented reference price can be read as a misleading discount.
2. **When is CPF asked at checkout?** Options: (a) always, on every checkout; (b) only for the payment methods that need it. Asking always may cost completed purchases on mobile.
3. **Which payment gateway?** Candidates to check (free test mode, Pix and card, hosted fields, webhooks, refunds): Mercado Pago, Asaas, Pagar.me. The PO's condition is that the sandbox is free. Not yet verified for any of them.
4. **Can the interest on card instalments be kept by the platform?** The PO wants to check "if there's interest in credit card payments and if we can keep that for us". It depends on the gateway and the account type; each candidate must be checked. If it can't be kept, options: (a) no instalment interest in v0.1, one card payment only; (b) instalments with the gateway's interest, as a pass-through cost.
5. **Exact wording of the "something changed" message** shown when an offer changes mid-checkout (PO decided the sense: something went wrong, refill CPF and card). Options: neutral ("something went wrong") or specific ("the price changed to X"). The shown price is not honoured under the decision.
6. **Fee values.** Flat part and percentage for Pix; the card fee structure (a percentage, a percentage plus a flat part, or the instalment margin from question 4); the numbers are the PO's.
7. **Unpaid orders.** How long a `pending` Pix or card order waits before it becomes `canceled`, and how a missed webhook is recovered (options: a periodic check of pending orders against the gateway; a daily reconciliation against settlements; both).
8. **Hold period source.** The PO said holds depend on the gateway (card d+15 or d+30, Pix d+7). Options: take the release date from the gateway's webhook or settlement report, or keep a per-gateway rule table as a fallback. The refund window's length (full refunds only) is also unset; the consumer-law 7-day right of withdrawal may apply.
9. **Access on refund and on chargeback.** Option: access is revoked in both cases (as written in F9 and F10); alternative: access is kept after a refund until the producer decides. This design needs the PO's choice.
10. **Who can request a refund?** Options: the producer, the buyer through a link, a back-office user, or any of them.
11. **Does v0.1 write to Harpy?** Options: (a) yes, record each sale's held and fee entries and show a read-only balance to the producer; (b) no, keep the order's amounts only, and add Harpy with withdrawals in v0.2. The producer balance is part of the original idea, withdrawals are not in v0.1.
12. **Negative balance details.** The rolling reserve's size and duration, and whether the platform may recover a negative balance from future sales.
13. **The activation email's sender.** Options: (a) Masquerade issues the token and sends the email through Herald; (b) the BFF asks Masquerade for the token and sends the email through Herald. Option (a) keeps the token inside Masquerade, which seems consistent with the rules but is not decided.
14. **A buyer who already has an account.** When the email matches an existing activated account, options: (a) an email telling them the purchase was attached, with a link to sign in; (b) no email. Either way the page must not reveal that the account exists.
15. **Which app uses which stack.** Options: producer app in Vue and checkout in React, or the reverse; the PO decided one stack per app and that both exist. Does the back office (Angular) exist in v0.1, and does it edit fee settings?
16. **What the buyer receives.** For a digital product, the email can carry the access link only, or a link to a file or a course page. The PO's delivery decision is the confirmation page plus an email; the content of a "product" in v0.1 (a file, a link, a text) is not defined.
17. **Webhook hardening beyond verification.** Options: re-fetch the payment's status from the gateway before granting access; check the amount and currency (written in F7); a short-lived link to the confirmation page.
18. **Stub shape.** The PO decided a stub per offer. Open: its length and randomness, the rate limit on lookups, and whether a per-product link also exists that resolves to the main offer.
19. **Producer data in Prince.** Whether a producer's CPF is needed at activation in v0.1 (withdrawals are v0.2) or only when withdrawals arrive, and whether the store name is personal data.
20. **Order model and the upsell.** Whether the v0.1 order carries a link to a parent order so that the v0.2 funnel and one-click need no migration of money data. One-click may also need the gateway to support reusable tokens (not verified).
21. **Phases of Vitae and Haven.** The roadmap has Phases 2 to 4 for Masquerade, Keeper and Harpy; Vitae, Haven and Herald (beyond its basics) have no phase before Phase 5. The PO sets their order when approving this list.
