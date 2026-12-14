## 1.0.7

- A new billing customer is chosen and saved on the device before it is created on the server, and every retry sends the same one. A lost response, a timeout or a failed save no longer leaves an extra customer on the server, which also counted as a second new customer. A gateway older than 14 December 2026 still works: it then chooses the customer, as before.

## 1.0.6

- Billing customers report when the app was installed on the device (iOS: the app's Documents folder; Android: Google's first install time). An existing user who updates into an Aplyna billing build is no longer counted as a new customer.
- Migrating from RevenueCat: purchases RevenueCat tagged with its own account ID (Google's obfuscated account ID, Apple's app account token when the App User ID is a UUID) are now adopted like untagged ones, so paying users keep access without tapping Restore. A purchase another Aplyna customer owns still moves only on Restore.
- Migrating from RevenueCat: `Purchases` keeps the App User ID RevenueCat saved on the device when the app passes none, instead of starting a new anonymous ID.
- The App User ID passed to `configure` now reaches the billing customer, also for a customer created on a new device or after a reinstall.
- iOS: lifetime and non-renewing purchases made before Aplyna are synced on launch, not only on Restore.
- Android: a plan change from a subscription bought before Aplyna no longer sets an account ID Google would refuse.

## 1.0.5

- Android: the SDK now needs Google Play Billing Library 8.3.0 or later instead of requiring 9.1.0. Gradle still resolves the highest version any library asks for, so an app on RevenueCat 11 (Billing 9.1.0) keeps 9.1.0. An app on RevenueCat 10, which is built and supported on Billing 8.3.0 only, no longer has Billing 9 forced on its RevenueCat SDK. Aplyna uses no Billing 9 API.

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
