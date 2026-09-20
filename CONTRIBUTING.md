# Contributing

Contributions that improve link parsing, bounded network handling, privacy, accessibility, tests, or the native iOS experience are welcome.

## Before opening a pull request

1. Keep the project free of third-party runtime dependencies unless the benefit and security cost are clearly justified.
2. Do not commit credentials, device identifiers, cookies, signed private URLs, real diagnostic logs, downloaded IPA files, or build output.
3. Use synthetic fixtures for tests. Do not add CI steps that probe third-party distribution sites.
4. Run the JavaScript and Python tests documented in `README.md`.
5. When changing Swift or the Xcode project, confirm the iOS simulator test and unsigned device build in GitHub Actions.

Keep pull requests focused and explain any change to privacy boundaries, network behavior, profile handling, or package verification.
