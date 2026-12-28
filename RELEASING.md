# Releasing Bloodline

Run these commands in `nix develop` from the repository root.

1. Set `@version` in `mix.exs`. Move unreleased changes into a versioned
   section in [CHANGELOG.md](CHANGELOG.md). If Blood was updated since the last
   release, say so there. In the README, update the dependency under **Installation**
   and the release tag in the flake references under **Other installation options**.
   Update the version of `blood-deps` in `flake.nix`.
2. Build and verify the release locally.

   ```sh
   just deps ci
   ```

   The checks run the README's terminal and `shout` examples in a new Mix
   project using the unpacked Hex package. They build that project as a
   dependency, run both programs in a Mix release and compile the terminal
   in a Nix sandbox.

   Open `doc/readme.html` and check that the README appears without its logo
   and badges.
3. Commit the release changes, but don't push `main` yet. Tag the commit and
   push only the tag. Replace 0.1.0 with the new version.

   ```sh
   git tag -a v0.1.0 -m "Bloodline 0.1.0"
   git push origin v0.1.0
   ```
4. Wait for the tag's checks to pass on Linux and macOS. Sign in with
   `mix hex.user auth` if needed. Use `mix hex.publish --dry-run` to build and
   check the package locally, then publish the package and its docs with
   `mix hex.publish`. See the [Hex publishing guide](https://hex.pm/docs/publish).
5. Follow the README in a separate Mix project, with the package from Hex.
   Run the README's `nix shell` command with the tag you pushed in step 3. Check the
   [Hex package](https://hex.pm/packages/bloodline) and the source links on
   [HexDocs](https://hexdocs.pm/bloodline/).
6. Push `main` once the package and docs are available. This keeps the
   website from linking to an unpublished release.

## Repository settings

- **Pages**: set the source to "GitHub Actions". The
  [site workflow](.github/workflows/site.yml) publishes `site/` to
  [GitHub Pages](https://mjrusso.github.io/bloodline/) when the site or its workflow
  changes on `main`.
- **Actions**: allow GitHub Actions to create pull requests. The
  [Blood workflow](.github/workflows/blood.yml) opens a pull request when
  `blood-nix` provides a newer version of Blood.
