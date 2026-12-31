# Signing this fork’s Apple Silicon releases

For `v1.1.0-dev`, both apps are built locally from the tagged commit,
signed with Developer ID, notarized together and stapled before packaging.
The release ZIP records the revision in `SOURCE_COMMIT` and the local build
in `BUILD_INFO.json`. Check the downloaded ZIP against `SHA256SUMS` and verify
both apps using the Gatekeeper commands below.

For `v0.*.*-dev` tags, the [release workflow](../.github/workflows/release.yml) packages two apps
from the same source commit. The `build` job creates the ad-hoc signing inputs.
Only the `sign` job has access to the environment secrets, and only `publish` can
write the release. The workflow keeps the intermediate Actions artifacts for
one day. Use the ZIP and checksum attached to the published release.

`macrdp.app` owns the LaunchAgent and the screen
recording and accessibility grants. `macrdpController.app` owns the camera
extension and carries the microphone driver installer. Install and update the
pair together.

## Configure the GitHub environment

In the fork’s **Settings → Environments**, create `release-signing`. Choose
**Selected branches and tags** and add a **Tag** rule for `v0.*.*-dev`. Leave branches
out of this environment. Protect who can create matching tags and review the
workflow and packaging scripts on the tagged revision. A tag restriction alone
does not establish that the tagged code is trusted.

Add `DEVELOPER_ID_G2_CA_BASE64` under **Environment variables** in the
same environment. It contains single-line Base64 of Apple’s **public**
`DeveloperIDG2CA.cer` intermediate certificate in DER format. The workflow
checks the decoded certificate’s SHA-256 against
`f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a` before
import. If Apple replaces the certificate, review the new certificate and
update the pin and variable together.

Use **Environment secrets** for the five values below. Do not put the contents
in a tracked file, workflow YAML, a repository variable, a release attachment
or a build log. A Base64 string can be decoded by anyone who can read it.

| Environment secret | Contents |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Single-line Base64 of a password-protected PKCS#12 export of the Developer ID Application identity and its matching private key. Export only this identity. |
| `DEVELOPER_ID_P12_PASSWORD` | Password used to encrypt that export. |
| `CONTROLLER_PROFILE_BASE64` | Single-line Base64 of the Developer ID provisioning profile for the controller’s App ID, with the System Extension capability and matching signing certificate. |
| `APPLE_NOTARY_ID` | Apple Account used for notarization. |
| `APPLE_NOTARY_PASSWORD` | App-specific password for notarization. Keep the primary Apple Account password and the Mac login password out of CI. |

The [camera setup guide](camera-extension-setup.md#building-the-fork-with-your-own-team)
describes the two bundle prefixes. The server keeps `com.clintcan.macrdp`.
The controller profile targets `io.github.zhangyxxyz.macrdp.controller` and
the extension adds `.camera`. A change of signing team or prefix requires
matching identifiers and profiles. Never pass the controller’s profile as the
server’s optional USB profile. The workflow stores `TEAM_ID` and
`CONTROLLER_BUNDLE_PREFIX` as non-secret identifiers. Review them when changing
the signing account. The [signing script](../packaging/sign-release.sh) imports
one identity into a temporary keychain, signs the nested code and its hosts,
submits both apps together to Apple and staples a ticket to each app.

The local Keychain profile `macrdp-fork-notary` belongs to the build Mac.
A hosted runner needs its own credentials. Ordinary CI and pull requests do
not need access to this signing environment. Treat the export and the notarization
password as independent credentials and rotate each if exposed.

## Release and verify

1. Run the regressions on `dev` and review the exact revision to be tagged.
   Match the `v` tag to the version in `Cargo.toml` and add a standalone
   changelog heading such as `## v0.20.0-dev`.
2. Push the reviewed version tag. The release job checks the source revision
   and packages the signed apps. Signing or notarization failures must be
   resolved before publishing. An ad-hoc build cannot activate this camera
   under normal macOS security settings.
3. Find the exact tag on the [releases page](https://github.com/zhangyxXyz/macrdp/releases).
   GitHub excludes prereleases from its latest stable release endpoint.
   The apps keep a numeric Apple bundle version and record the full development
   version in `MacrdpReleaseVersion`. Download the ZIP and `SHA256SUMS` from
   the same release. Run the following
   in the download directory for v0.20.0-dev, using a fresh destination.

```sh
shasum -a 256 -c SHA256SUMS
out="$(mktemp -d)"
ditto -x -k macrdp-v0.20.0-dev-aarch64-apple-darwin-app.zip "$out"
for app in "$out/macrdp.app" "$out/macrdpController.app"; do
  codesign --verify --deep --strict --verbose=2 "$app" || exit 1
  spctl --assess --type execute --verbose=2 "$app" || exit 1
  xcrun stapler validate "$app" || exit 1
done
cat "$out/SOURCE_COMMIT"
```

Compare `SOURCE_COMMIT` with the tag’s commit. Inspect the controller’s
`Contents/Library/SystemExtensions` directory and check the camera’s signature
and entitlements with the [camera verifier](../scripts/check-camera-bundle.py).
A checksum verifies the download against the supplied digest. Signature and
Gatekeeper checks verify the application identities. Installing the apps still
requires local permission grants and approval of the camera extension.

The distributed apps contain public signing information, including the
developer identity. Keep private keys, passwords and the temporary signing
keychain outside the package. End users need no access to the developer’s
Apple Account or signing secrets.
