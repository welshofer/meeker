## Summary

<!-- Explain what this pull request changes and why. -->

## Type of Change

- [ ] Bug fix
- [ ] New feature or Live Voice tool
- [ ] Research / White Paper / Google Slides / Audio Studio enhancement
- [ ] iOS UI, Widget, or Accessibility polish
- [ ] Documentation / DevEx / CI

## Verification Checklist

- [ ] `cd cloud && TZ=UTC npm run check && npm run build` passes
- [ ] `cd ios/Packages/MeekerCore && swift test` passes
- [ ] `make ios-build` succeeds (unsigned generic iOS build)
- [ ] No secrets, personal project IDs, `Local.xcconfig`, `.env`, `.firebaserc`, or `GoogleService-Info.plist` included
- [ ] Updated docs (`README.md`, `docs/CAPABILITIES.md`, `docs/ARCHITECTURE.md`, or OpenAPI spec) if routes or tools changed
