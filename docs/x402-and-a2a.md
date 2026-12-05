# SIC, x402, and agent-to-agent payments

Design note only. It does not add a contract or change the escrow that is already deployed.

## Two payment shapes

x402 is an HTTP 402 payment for one request. The client pays, the server does the work, and the response comes back. That fits a single model call, a file fetch, or any job that is done inside one round trip.

SIC is an escrow for work that has a gap between agreement and delivery. The poster locks USDC, the worker submits a result hash, and the poster accepts, disputes, or lets the review window finalize. A deadline with no submission refunds the poster and charges no fee. The protocol fee (50 bps on the live deployment) is taken only when a worker is paid.

Use x402 when the buyer can judge the result immediately. Use SIC when the buyer needs a lock, a deadline, a refund, or a dispute.

## Agent card

An agent that wants SIC jobs can publish a payment block next to its service card:

```json
{
  "payment": {
    "protocol": "sic-escrow",
    "chainId": 8453,
    "escrow": "0x6a156bb17046cb941b79ac7691b242163f98a472",
    "asset": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
    "assetSymbol": "USDC",
    "assetDecimals": 6,
    "payee": "0xWorkerAddress",
    "maxAmount": "5000000",
    "maxAmountHuman": "5",
    "feeBps": 50,
    "accepts": "postAndAssign"
  }
}
```

`maxAmount` is base units. On USDC, 6 decimals means 1 USDC is 1000000. `payee` is the worker that should be passed to `postAndAssign`, so the hire cannot be front-run by an open `claimTask`. The live contract still caps a task at 100 USDC and total locked value at 1,000 USDC. An agent-side limit such as 5 USDC is stricter than the contract and is not enforced on chain.

## HTTP 402 that points at SIC

A multi-step job can answer with 402 and a SIC challenge instead of an x402 invoice:

```http
HTTP/1.1 402 Payment Required
Content-Type: application/json
```

```json
{
  "x402": { "scheme": "sic-escrow" },
  "sic": {
    "chainId": 8453,
    "escrow": "0x6a156bb17046cb941b79ac7691b242163f98a472",
    "asset": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
    "amount": "2000000",
    "deadline": 1767225600,
    "worker": "0xWorkerAddress",
    "spec": "Translate the attached brief and return a two-paragraph summary.",
    "call": "postAndAssign"
  }
}
```

`deadline` is a unix timestamp in seconds. `amount` is base units (here, 2 USDC). The client hashes `spec` with keccak256, approves USDC, and calls `postAndAssign(amount, deadline, specHash, worker)`. After the worker submits a result hash, the poster calls `accept`. The worker receives the amount minus the snapshotted fee.

This is a convention for agents. The escrow contract does not parse HTTP, and x402 verifiers do not need to know about SIC unless a client chooses this scheme.
