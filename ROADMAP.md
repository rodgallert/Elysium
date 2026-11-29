# Elysium roadmap

> **Draft.** Phase 0 and the Environments phase are concrete; the Prince design (Phase 1) and the
> Masquerade phase (Phase 2) are next; every later phase is a provisional outline and gets its tasks
> at the planning meeting before it starts. The PO decides scope and order; this file records it.

The design lives in `Docs/platform-design.md`. This file says what gets built, in which order, and
when each phase counts as done. Tick a box when its ticket merges into `main`.

**Build order: product-first** (`Docs/workflow.md`, "Product-first design"). A product is designed
first; its design lists the shared services it needs and what it expects from each; each service is
designed against those expectations; the product is built last, on top of the real services. The
phases below follow that loop for Prince; the next product repeats it, designing only the services
that are missing or need to change. Shared services stay generic: rules specific to one product
live in that product's backend-for-frontend (BFF), never in a shared service.

## Milestones (one per release part)

Each release part (a service, or one of the parts a service declares) is released on its own, with
its own version, tag and GitHub Release (`Docs/workflow.md`, "Releases"). A GitHub milestone is one
release of one part, named after the part; `docker-compose.prod.yml` lists what's in production.
Prince's split into parts isn't decided yet (Phase 1, Prince design), so "Prince v0.1" stands for the
whole service until then.

| Milestone | Comes from | What it gives |
|---|---|---|
| Masquerade v0.1 | Phase 2 (provisional) | Sign up and sign in once (password, Google or passkey), product activation, sign out everywhere on demand |
| Keeper v0.1 | Phase 3 (provisional) | One entry point for every API, with token and revocation checks |
| Prince v0.1 | Phases 0 and 5 (provisional) | Prince's existing APIs and frontends, signing in through Masquerade |
| Harpy v0.1 | Phase 4 (provisional) | Producer balances and withdrawals on a double-entry ledger |
| later | 6+ | Haven (files), Vitae (payments), Tithe (billing), a second product |

## Phase 0: Workflow and foundations

The repo runs on the ticket workflow, and the work already done locally is landed through it.

- [x] Workflow and tooling: `CLAUDE.md`, `Docs/workflow.md`, ticket and review checklists, board scripts, boundary check
- [x] CI: build and test every .NET solution, build and lint every frontend, run the boundary check, skip Markdown-only changes
- [x] Repository settings: squash merges only, branches deleted on merge, `main` protected (changes only through pull requests; required checks once a check runs on every PR, Markdown-only included), labels, the "Elysium" project board, milestones
- [x] Prince infrastructure fixes: frontend healthchecks, proxy redirects keeping the port, Postgres reachable from the host
- [x] Prince frontends restructured onto `/vue`, `/vue/checkout`, `/react`, `/react/checkout`
- [x] File storage on Silo (`pgsty/silo`, pinned release) instead of MinIO, with the bucket created by its bundled client
- [x] Publish development images: every merge into `main` builds and pushes every service image to `ghcr.io/rodgallert/elysium-<service>-<component>:main` (and `:main-<short sha>`), with build provenance
- [x] Release automation: `docker-compose.prod.yml` as the list of what's in production, pinned by tag and digest and checked in CI; a prepare run builds and pins a release PR's images; merging the release PR tags them, creates `<part>-v<x.y.z>` and the GitHub Release; a dry-run mode
- [x] Platform design document (`Docs/platform-design.md`)
- [x] README: what Elysium is now, and a "How this is built" section (AI-assisted development, with the architecture, reviews and decisions owned by the author)

**Done when:** a clean clone, `docker compose up` in `Prince/`, and every route answers, file storage included; a ticket PR shows a green CI build, goes through review on the board, and its merge publishes development images.

## Environments

Prince runs as two isolated stacks, production and development, behind one loopback-only edge proxy
(`Docs/environments-design.md`; epic #62). Hardening (epic #63) runs in parallel.

- [x] Environments design record and this phase (#69)
- [x] Bookkeeping scripts: `tools/ticket.sh` (#70), `tools/pr.sh` (#71), `tools/wt.sh` (#72), each with a stubbed-`gh` test harness
- [x] Proxy resolver fix and nginx upgrade: upstreams re-resolved, images off nginx 1.27 (#73, with #36)
- [x] Compose health and ordering: restart policies, narrower dependencies, health timings, image-name check (#74)
- [x] Edge proxy: `elysium-edge` network, loopback-only bindings, Host routing with a per-environment allow-list (#75)
- [ ] Prod/dev stacks and env files (#76)
- [ ] Per-app up/down, dev-update and the `elysium.needs` label parser with a no-op reference-count hook (#77)
- [ ] Runtime baseline and lint (#78)
- [ ] Silo hardening: console profile off by default, non-root storage user, bucket quota, credentials off argv (#79)
- [ ] CI env-check under busybox (#80)
- [ ] `mem_limit` at 2x the measured peak (#81)

**Moved out:** `/ready` endpoints and the Prince carry-over list go to the Prince design sprint; token
401 across environments, CORS and sign-in isolation go to Phase 2 (Masquerade) as test debt, written as skipped
cases that name their precondition; the real shared-service reference counting goes to the first
shared-service compose (its acceptance list is in `Docs/environments-design.md`).

**Done when:** the 10-minute check passes: both stacks are running (prod and dev answer on their
hostnames); sign-in isolation between them is noted as Phase 2 test debt; stopping dev leaves
production answering 200; a missing key is refused before any container starts.

## Phase 1: Prince design

Prince is designed first, as a small v0.1 design, not a full product specification
(`Docs/workflow.md`, "Product-first design"). The design is a document in `Prince/Docs/`.

- [ ] Scope: what Prince v0.1 is and is not
- [ ] Main flows: the few user flows that decide what the shared services must offer (sign-in, a producer's content and sales, a withdrawal)
- [ ] Service list: the shared services Prince v0.1 needs, and for each one what Prince expects from it and the minimum scope for v0.1, split into missing services and changes to existing ones, each change marked additive or breaking, with each expectation stated in product-neutral terms and every rule specific to Prince kept for its BFF
- [ ] Prince's own carry-over: the open items from the Phase 0 review that belong to Prince (jobs admin login, Dockerfile layers, `/ready` endpoints, the single shared database in `Prince/CLAUDE.md`), each fixed, scheduled or dropped

**Done when:** the PO approves the design and its service list. The phases after this one are
provisional until then; the approved list sets their scope and order.

## Phase 2: Masquerade (accounts)

Masquerade is the first service in dependency order. It starts with its design checked against
Prince's expectations from the Prince design; then v1 is built.

Detailed design:

- [x] Data model: accounts, login methods, shared personal data with verification status, product activations, sessions
- [x] Endpoints and flows: OIDC endpoints, sign-up, sign-in per method, password reset, activation, session list, sign-out (one / everywhere / per product)
- [x] Sign-in and activation screens (hosted by Masquerade on `accounts.localhost`)
- [x] Revocation store layout and Keeper's check
- [ ] Moving to the agreed repository layout (`Docs/platform-design.md`, section 17): the root `docker-compose.yml`, hostnames (section 18), and which parts of Prince's code move to which service
- [x] Threat model for the first version, mapped to the OWASP requirements in the design
- [ ] Design tokens and the Elysium palette (dark and light), the component spec, the token generator and its drift check
- [ ] React Material 3 library evaluation (time-boxed)

**Design done when:** the PO approves the detailed design and it has been checked against Prince's
expectations from Phase 1; every open question in it is answered or parked with a reason.

Build (outline, provisional): email + password, Google, passkeys; account activation per product;
email sending for verification and reset (Herald basics); token issuing with revocation; security
notifications; session list. Test debt from the Environments phase (a dev token refused by
production, CORS, sign-in isolation) is written as skipped cases and enabled here.

## Phase 3: Keeper (outline, provisional)

The YARP gateway with token validation and the revocation check, replacing Prince's nginx; hostnames
per app.

## Phase 4: Harpy (ledger) (outline, provisional)

Double-entry ledger with holds and idempotent writes; RabbitMQ and Wolverine introduced with the
first events. Each further service Prince's design lists gets a phase of its own in the same way
(its design first, checked against Prince's expectations).

## Phase 5: Prince build (outline, provisional)

Prince's backend-for-frontend signs users in through Masquerade and moves producer balances and
withdrawals onto Harpy; the frontends use the BFF. The frontends move to Material 3 (Vuetify 4; the
chosen React library), themed from the shared design tokens, with i18n catalogues and the account
preferences (theme, language). The BFF holds Prince's own rules.

## Hardening

Pipeline hardening (repository, CI and supply chain: H1 to H8, epic #63) runs in parallel from now
on. Runtime hardening needs running services, so it is planned after the Prince build phase, against
the running stack: Compose secrets (#92), internal networks (#93, #100) and the first black-box test
run (#101).

## Later (outline)

Haven (files), Vitae (payments), Tithe (billing), TOTP as a second factor, the colour-vision mode, a
second product.

**No single point of failure** — no one component may take every product down: Redis with replicas and
automatic failover (writes waiting for a replica), several instances of Keeper and Masquerade, Postgres
high availability, and a test that each component can fail without a full outage.

**Elysium on Kubernetes: zero-trust networking** — a service mesh with automatic mutual TLS between
every service, network policies, service identities on every internal call, and revocation checkable
by any service (`Docs/platform-design.md`, section 20).
