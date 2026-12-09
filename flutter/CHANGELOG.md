## 1.0.4

- Android: a purchase now returns Google Play's order ID (`StoreTransaction.transactionIdentifier`), its purchase token and Google's purchase time. Before, the order ID was empty and the purchase date came from the phone's clock.
- Android: a release build that a Google Play license tester buys from moves itself to Sandbox. Google does not tell apps which accounts are license testers, so the first test purchase, which the production check rejects as a test purchase, is re-sent to the Sandbox customer as a restore; later launches start in Sandbox.

## 1.0.3

- iOS: purchases work in the Simulator and in every sandbox build. The store environment is now sandbox as soon as one sign says so: the Simulator, a `sandboxReceipt` receipt (TestFlight, development and App Review builds) or a verified app transaction that is not production. Before, an install with no readable app transaction and no sandbox receipt was taken for production, so an app with only sandbox enabled was refused before the App Store sheet opened. The purchased transaction's signed environment is still verified on the device and on the server.

## 1.0.2

- iOS purchases open the App Store sheet sooner: loading offerings also reads what checkout needs (billing customer, store environment, product mapping), so `purchasePackage` no longer waits on the network at the tap.
- iOS: a purchase is no longer stopped before the App Store sheet when Apple returns no app transaction (development builds without a sandbox account, App Store outages). The purchased transaction's signed environment is still verified on the device and on the server.
- `Aplyna.setMetaAttribution` reports the identifiers the Meta Conversions API integration needs (billing App User ID, Meta anonymous ID, optional advertising ID supplied by the app). The SDK never reads an advertising ID and never shows the tracking prompt.
- `Aplyna.billing` on iOS: `automatic` environment, `serverCredential()` for the app's own backend, introductory offers with eligibility, regular price and period on products, consumables and non-consumables.
- Android billing (not released; under device validation): base plans and offers as `subscriptionOptions` with a `defaultOption`, `purchaseSubscriptionOption`, one-time products and an explicit restore.

## 1.0.1

- First pub.dev release. Package metadata, MIT licence and documentation links.
- `Aplyna.trackAdMobRevenue` sends Google Mobile Ads paid events (original micros, currency and precision) through native tracking.
- Billing is an early-access iOS pilot (StoreKit purchases, restore and server-verified entitlements). Android billing is not released.

## 1.0.0

- `Purchases` types with RevenueCat-style names: configure, offerings and packages, purchase, customer info, restore, log in and out, customer attributes and update listeners. Not a drop-in replacement for RevenueCat.
- Offerings from the Aplyna product catalog with live store prices.
- Customer attributes and app user ID.
- Clear network errors and last verified customer info when offline.
- Android: Google Play billing code in the shared Kotlin core (not released; under device validation).
- The original `Aplyna.billing` API and the events, assignments and remote configuration API are unchanged.
