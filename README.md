<p align="center">
  <a href="https://aplyna.com">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/aplyna-logo-dark.svg">
      <img src="assets/aplyna-logo.svg" alt="Aplyna" width="260">
    </picture>
  </a>
</p>

# Aplyna SDK

Add in-app purchases and subscriptions to your app with [Aplyna](https://aplyna.com), the in-app purchase and subscription platform for mobile apps. This repository holds the client SDKs: an early-access iOS billing pilot (StoreKit purchases, restore and server-verified entitlements) for Swift, React Native and Flutter, plus consent-based events, stable assignments and cached remote configuration on iOS and Android.

[![npm](https://img.shields.io/npm/v/@aplyna/react-native?label=npm)](https://www.npmjs.com/package/@aplyna/react-native) [![pub.dev](https://img.shields.io/pub/v/aplyna?label=pub.dev)](https://pub.dev/packages/aplyna)

[Docs](https://aplyna.com/docs) · [Add in-app purchases](https://aplyna.com/add-in-app-purchases) · [Billing quickstart](https://aplyna.com/docs/billing-quickstart) · [What is available today](https://aplyna.com/docs/availability) · [Pricing](https://aplyna.com/pricing)

> **Status.** The iOS billing pilot has recorded physical Apple Sandbox lifecycle checks; it is not a general production-readiness claim. Android Play Billing is under device validation and not released.

| Platform         | Folder                         | Billing      | Events and configuration | Install                                              |
| ---------------- | ------------------------------ | ------------ | ------------------------ | ---------------------------------------------------- |
| iOS (Swift)      | [`ios`](ios)                   | Pilot        | Yes                      | Swift Package Manager: this repository, from `1.0.1` |
| React Native     | [`react-native`](react-native) | iOS pilot    | iOS and Android          | `npm install @aplyna/react-native`                   |
| Flutter          | [`flutter`](flutter)           | iOS pilot    | iOS and Android          | `flutter pub add aplyna`                             |
| Android (Kotlin) | [`android`](android)           | Not released | Yes                      | Gradle module from this repository                   |

## Quick start (Swift, Apple Sandbox)

Use the iOS store key of your app from **Apps & API keys** in the Aplyna dashboard.

```swift
import Foundation
import Aplyna

let billing = try AplynaBillingClient(
    gatewayURL: URL(string: "https://aplyna.com/api/billing")!,
    sdkKey: "YOUR_IOS_APP_SDK_KEY",
    environment: .sandbox,
    sandboxOnly: true
)

// Run in an async context.
let products = try await billing.mappedProducts()
let customerInfo = try await billing.syncPendingPurchases()
```

React Native and Flutter use `Aplyna.billing` with the same steps: `configure`, `products`, `purchase`, `restore` and `sync`. See the [billing quickstart](https://aplyna.com/docs/billing-quickstart) for each platform.

Render the returned product names and localized prices, call purchase only after the user selects a product, and offer Restore purchases as a separate action. Access comes only from purchases the Aplyna service has verified with the store.

## Not included yet

- Android billing (Play Billing is under device validation).
- Sharing purchases between devices, promotional offers, offer codes and eligibility checks, paywall UI, customer center and web purchases.
- The `Purchases` types in the source use RevenueCat-style names. They are not a drop-in replacement for RevenueCat; migration is evaluated per app ([guide](https://aplyna.com/docs/migrate-from-revenuecat)).

## Requirements

iOS 16+ (StoreKit 2), Android API 23+, Flutter 3.24+, React Native 0.76+ (new architecture).

## License

[MIT](LICENSE)
