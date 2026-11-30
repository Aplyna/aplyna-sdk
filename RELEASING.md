# Releasing

Releases are automatic. Every package in this repository shares one version.

1. Set the new version everywhere it is written (package manifests, podspecs,
   Gradle files and the `sdk_version` each native core reports):

   ```sh
   node scripts/version.mjs set 1.2.3
   ```

2. Add a `## 1.2.3` entry to `flutter/CHANGELOG.md`.
3. Merge to `main`.

When `main` carries a version without a tag, [`release.yml`](.github/workflows/release.yml)
runs every SDK's tests and then pushes the tag. The tag is the Swift Package
Manager release. The same workflow then starts [`publish.yml`](.github/workflows/publish.yml)
on that tag, which publishes `@aplyna/react-native` to npm and `aplyna` to pub.dev, then
creates the GitHub release with the changelog entry.

npm and pub.dev trust `publish.yml` through GitHub's OIDC identity, so no
registry token is stored in this repository. A failed publish can be re-run:
each step skips a version its registry already has. Pull requests run the same
tests through [`checks.yml`](.github/workflows/checks.yml).
