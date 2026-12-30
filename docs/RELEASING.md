# Releasing Scuttle

The [release workflow](../.github/workflows/release.yml) runs on a stable `vX.Y.Z` tag pushed by `osykdev` to `osykdev/scuttle`. It checks that every commit reachable from the tag has the expected author and committer. Use a normal single-branch push. Keep local backups and editor checkpoints private.

## Before tagging

1. Check the local author and committer with `git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT`. Both should be `osykdev <375011024+osykdev@users.noreply.github.com>`.
2. Confirm the version in `Resources/Info.plist` and [the changelog](../CHANGELOG.md). Put the GitHub release body in `docs/releases/vX.Y.Z.md`. If omitted, GitHub generates the notes.
3. In the **Scuttle** repository, set the Actions secret `HOMEBREW_TAP_GITHUB_TOKEN` to a fine-grained token owned by `osykdev`. Grant **Contents → Read and write** on just `osykdev/scuttle` and `osykdev/homebrew-tap`. This token publishes the release and commits the cask under the same account. [GitHub scopes the built-in token to one repository](https://docs.github.com/en/actions/concepts/security/github_token).
4. Check the candidate locally. Use the intended version in place of `0.1.0`.

```sh
swift test
VERSION=0.1.0 bash scripts/bundle.sh --universal
(cd dist && shasum -a 256 -c Scuttle-0.1.0.zip.sha256)
```

Check the bundle’s version, icon and menu bar behavior. The default build is ad hoc signed and unnotarized. Leave the Gatekeeper notice in the install instructions and release notes.

## Publication

After approval, push the reviewed `main` branch and the single corresponding version tag. The workflow packages both architectures, uploads the ZIP and its checksum, then updates only `Casks/scuttle.rb` in the tap. The cask uses the digest of the archive produced by that run.

If only the tap job fails, fix its credentials or branch permissions and re-run **failed jobs**. Keep the published ZIP intact. Verify the cask on a clean Mac with `brew install --cask osykdev/tap/scuttle` and compare the installed version with the release.
