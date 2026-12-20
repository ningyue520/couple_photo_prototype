# V12.4 LAN Receive Retry

## Contract

Incoming LAN envelopes remain available until their projections are saved. A failed envelope or an interrupted batch must remain eligible for another pull. Successful projections must not be applied twice. Pending projections must be retried even when the next pull is empty.

## Verification

- Simulate a projection failure followed by recovery without a new incoming envelope.
- Simulate a multi-envelope LAN page with a failure before the last envelope and check that a retry can process the remainder.
- Preserve the existing bounded in-memory buffer and record that it does not provide crash-durable delivery.

## Constraints

Preserve the existing transport protocol and pairing behavior. Confirm the actual publication and persistence paths before claiming durable delivery.
