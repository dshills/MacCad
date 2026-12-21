[← Specification index](../../SPEC.md)

# 10. Failure and user feedback

| Failure | Required visible outcome and durable state |
| --- | --- |
| Invalid numeric entry or wrong selection | Mark the field or selection and keep the command open. Do not publish a document change. |
| Invalid shape, kernel operation error, or solver failure | Report the relevant typed failure. Keep the last committed revision available for edit or save. Preserve any valid independent branches. |
| Referenced topology gone or ambiguous | Identify the dependent feature as Blocked, show the invalid reference and replacement action, and keep that feature out of the current geometric result. |
| Canceled or superseded job | Stop showing the job as active, discard any later result, and keep committed state. Export completed before cancellation remains successful. |
| Invalid file, unsafe package, or missing required payload | Report the path or item implicated in the open dialog, preserve the original file, and keep the active document as it was. The diagnostic log shall omit paths by default per ARCH-02. |
| No write permission, insufficient storage, or external file change | Keep the dirty document in memory. For permission or storage failure during Save, offer Save a Copy and Cancel. For external file changes, use the three actions specified in FILE-07. |
| App exits unexpectedly | Offer recovery from the last successful recovery snapshot and label recovered copies. If no snapshot completed, the last completed save is the recovery point. |
