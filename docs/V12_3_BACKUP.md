# V12.3 Backup Export Verification

## Goal

A successful export receipt distinguishes a fully checked saved copy from one a document provider cannot reopen. The check decrypts the private staging file with the same passphrase, validates every archive entry against its manifest size and SHA-256, consumes the final authenticated chunk, and compares the selected destination against the staged bytes with a strict length bound. No archive content is restored or published.

## Contract and acceptance

- A readable destination must match the staged bytes and pass the archive and cryptographic checks before the UI says integrity checked. Truncation, alteration, malformed entries, invalid manifest, missing authenticated tail and invalid passphrase fail.
- A provider which cannot open the document for reading retains the existing export success behavior and reports verification unavailable. Failure once a stream has opened is an export verification failure, never a verified receipt. Preserve the completed destination on verification errors.
- The receipt includes existing counts, encryption and vault inclusion. A verified archive is not described as a verified restore. No passphrase, URI or user content is logged.
- Export stage existing free-space estimation and safety margin remain in effect. Check low-space rejection and interruption cleanup with focused tests. SAF provider space may not be measurable and runtime write errors remain possible.
- Verification uses bounded buffers and does not extract photos or plaintext to disk. Vault files remain encrypted data inside the archive.
- Validate with generated archives, encrypted and unencrypted; altered content, truncated destination, incorrect passphrase, unavailable and failing readers. Actual SAF providers and physical interruption remain device acceptance.