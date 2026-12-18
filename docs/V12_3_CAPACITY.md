# O-26 transfer capacity

Before any incoming chunk changes the staging journal, reserve room for the remaining ciphertext, index hashes and an authenticated output plus a 16 MiB margin. Repeat before streaming publication. Interrupted writes retain the last valid prefix when preflight fails. Offset queries must remain available at zero space. Reject low space with an IOException classified as disk_full. Use an injected filesystem result in a real temporary directory. Check restart, replacement, publication and successful completion after freeing capacity. No permission changes, no original deletion.

Storage audit carries an optional lowSpace boolean below 500 MB, without exposing exact device capacity. Older hosts omit the field. Allow useful small operations. Before snapshot replacement (including duplicate cleanup), check space for the actual encoded temporary payload. Keep existing write-time I/O and rollback handling. Test audit warning and refresh after cleanup.
