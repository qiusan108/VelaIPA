# Privacy

VelaIPA is designed to work locally and does not include analytics, advertising SDKs, crash-reporting SDKs, or a VelaIPA-operated backend.

## Network activity

- The app connects only to URLs entered by the user or discovered from pages the user opens.
- The embedded browser uses a persistent WebKit data store. Cookies are copied to the bounded resolver only so the same user-initiated web session can resolve manifests and package links.
- TestFlight invite inspection connects to Apple's public TestFlight page.
- VelaIPA does not upload saved IPA files, browsing data, or device identifiers to a VelaIPA service.

The destination website can still observe normal browser and HTTP request information, including the user's IP address and the data that its own page collects. VelaIPA cannot control a third-party site's privacy practices.

## Local data

- Downloaded IPA files and their metadata are stored in the app's Application Support directory.
- The user can export a saved file through the iOS share sheet or delete it from the app.
- Removing the app removes its local container according to normal iOS behavior.

## Diagnostic logs

Exported diagnostics contain event names, redacted URLs and semantic route state. Query values, cookies, Authorization headers, request bodies and device identifiers are intentionally omitted. Paths that look like opaque identifiers are redacted before export.

## Configuration profiles

VelaIPA can inspect a downloaded profile's structure and hand the original file to iOS. The app does not install profiles itself, perform MDM enrollment, or read the system MDM command channel. Final profile installation always remains under iOS control.
