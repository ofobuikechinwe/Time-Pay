# Time-Based Payment Streaming Protocol

A Clarity smart contract for the Stacks blockchain that enables continuous, block-based payment flows. This protocol supports salary payments, token vesting schedules, subscriptions, and progressive fund releases using precise time-weighted calculations.

## Overview

The Payment Streaming Protocol allows users to create payment streams that release funds progressively over time based on block height. Instead of traditional lump-sum payments, funds are earned continuously and can be withdrawn at any point during the streaming period.

## Features

- **STX and SIP-010 Token Support**: Create streams for native STX or any SIP-010 fungible token
- **Time-Weighted Calculations**: Precise, proportional fund releases based on elapsed blocks
- **Flexible Withdrawals**: Recipients can withdraw earned funds at any time
- **Stream Cancellation**: Senders can cancel streams with automatic fair distribution
- **Escrow Security**: All funds are held securely in the contract until earned or refunded

## Use Cases

- Payroll and salary distribution
- Token vesting schedules for team members and investors
- Subscription-based service payments
- Milestone-based project funding
- Continuous royalty or revenue sharing

## Core Functions

### Creating Streams

#### create-stx-stream
```clarity
(create-stx-stream (recipient principal) (start-block uint) (end-block uint) (amount uint))
```
Creates a new STX payment stream. Transfers the total amount to contract escrow and returns a unique stream ID.

**Parameters:**
- `recipient`: Principal who will receive the streamed funds
- `start-block`: Block height when streaming begins
- `end-block`: Block height when streaming completes
- `amount`: Total STX amount to be streamed (in micro-STX)

**Returns:** Stream ID (uint) on success

#### create-token-stream
```clarity
(create-token-stream (recipient principal) (token <sip-010-token>) (start-block uint) (end-block uint) (amount uint))
```
Creates a new SIP-010 token payment stream. Transfers the total token amount to contract escrow and returns a unique stream ID.

**Parameters:**
- `recipient`: Principal who will receive the streamed tokens
- `token`: SIP-010 token contract reference
- `start-block`: Block height when streaming begins
- `end-block`: Block height when streaming completes
- `amount`: Total token amount to be streamed

**Returns:** Stream ID (uint) on success

### Withdrawing Funds

#### withdraw-from-stx-stream
```clarity
(withdraw-from-stx-stream (stream-id uint))
```
Allows the recipient to withdraw earned STX from an active stream. Calculates the withdrawable amount based on elapsed blocks and updates the withdrawal record.

**Returns:** Amount withdrawn (uint) on success

#### withdraw-from-token-stream
```clarity
(withdraw-from-token-stream (stream-id uint) (token <sip-010-token>))
```
Allows the recipient to withdraw earned tokens from an active stream. The provided token must match the stream's token.

**Returns:** Amount withdrawn (uint) on success

### Canceling Streams

#### cancel-stx-stream
```clarity
(cancel-stx-stream (stream-id uint))
```
Allows the sender to cancel an active STX stream. Automatically distributes earned funds to the recipient and refunds unearned funds to the sender.

**Returns:** true on success

#### cancel-token-stream
```clarity
(cancel-token-stream (stream-id uint) (token <sip-010-token>))
```
Allows the sender to cancel an active token stream. Distributes funds proportionally between recipient and sender.

**Returns:** true on success

### Read-Only Functions

#### get-stream-details
```clarity
(get-stream-details (stream-id uint))
```
Returns complete information about a stream including sender, recipient, token address, timeframe, amounts, and termination status.

#### get-withdrawable-amount
```clarity
(get-withdrawable-amount (stream-id uint))
```
Calculates and returns the current withdrawable balance for a given stream based on elapsed time.

#### get-stream-status
```clarity
(get-stream-status (stream-id uint))
```
Returns the current status of a stream: "active", "completed", "completed-with-balance", or "terminated".

## Payment Calculation Logic

The contract calculates withdrawable amounts using the following formula:

```
earned_amount = (total_amount * elapsed_blocks) / total_duration
withdrawable_amount = earned_amount - already_withdrawn
```

For completed streams (current block >= end block), the entire remaining balance becomes withdrawable.

## Error Codes

- `ERR-UNAUTHORIZED-ACCESS (100)`: Caller not authorized for this operation
- `ERR-STREAM-NOT-FOUND (101)`: Stream ID does not exist
- `ERR-ALREADY-TERMINATED (102)`: Stream has been terminated
- `ERR-INSUFFICIENT-FUNDS (103)`: Insufficient balance for operation
- `ERR-INVALID-TIME-PARAMS (104)`: Invalid time parameters provided
- `ERR-INVALID-AMOUNT (105)`: Invalid amount specified
- `ERR-STREAM-COMPLETED (106)`: Stream has completed
- `ERR-NO-WITHDRAWABLE-FUNDS (107)`: No funds available for withdrawal
- `ERR-SAME-SENDER-RECIPIENT (108)`: Sender and recipient cannot be the same
- `ERR-ZERO-AMOUNT (109)`: Amount cannot be zero
- `ERR-INVALID-STREAM-ID (110)`: Invalid stream ID provided

## Security Considerations

- All funds are held in contract escrow until earned or refunded
- Only recipients can withdraw from their streams
- Only senders can cancel streams they created
- Stream IDs are validated before operations
- Token addresses are verified to prevent mismatched withdrawals
- Time parameters are validated to prevent invalid configurations

## Example Usage

### Creating a 1-year STX salary stream
```clarity
;; Stream 120,000 STX over approximately 1 year (52,560 blocks)
;; Assuming current block is 100,000
(contract-call? .payment-stream create-stx-stream
  'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM
  u100000    ;; start block
  u152560    ;; end block (52,560 blocks later)
  u120000000000  ;; 120,000 STX in micro-STX
)
```

### Withdrawing earned funds
```clarity
;; Recipient withdraws earned STX
(contract-call? .payment-stream withdraw-from-stx-stream u1)
```

### Canceling a stream early
```clarity
;; Sender cancels stream, triggering automatic distribution
(contract-call? .payment-stream cancel-stx-stream u1)
```