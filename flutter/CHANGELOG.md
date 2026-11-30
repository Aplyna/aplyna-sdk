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
