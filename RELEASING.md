# Making a release

The installers (`install.sh`, `install.ps1`) download the files of the latest GitHub release. The
workflow `.github/workflows/release.yml` builds and publishes those files when a version tag is pushed.

1. Set the same version in three places:
   - `pyproject.toml` (`version = "X.Y.Z"`);
   - `karyosort.py` (`__version__ = "X.Y.Z"`);
   - `native/rust/Cargo.toml` (`version = "X.Y.Z"`).
2. Add the changes to `CHANGELOG.md`, and update `version` and `date-released` in `CITATION.cff`.
3. Commit, then tag and push:
   ```sh
   git tag vX.Y.Z
   git push origin main vX.Y.Z
   ```
4. The workflow checks that the tag matches the versions, then:
   - builds `karyosort-rs` for Linux (x86_64, ARM64), macOS (Apple silicon, Intel) and Windows (x64);
   - builds the Python wheel and source distribution;
   - creates the GitHub release with these files, `install.sh`, `install.ps1` and `SHA256SUMS`.
5. Test the installers from the release:
   - Linux/macOS: `curl -fsSL https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.sh | sh`
   - Windows: `irm https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.ps1 | iex`
6. Optional: archive the release on Zenodo for a DOI (connect the repository at zenodo.org first, then every release is archived).

To build the files without publishing, run the workflow by hand (Actions → release → Run workflow). The files are attached to the run as the `release-files` artifact.
