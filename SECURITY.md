# Security policy

**SIC is not independently audited.** The deployed escrow (Base mainnet, `0x6a156bb17046cb941b79ac7691b242163f98a472`) has only been reviewed by an AI agent plus tests and Slither. See `SECURITY_REVIEW.md`. Treat it as unaudited software.

## Limits that bound the damage

- 100 USDC per task, 1,000 USDC total locked. Hard-coded ceilings. The owner can lower them but never raise them above these values.
- The owner cannot move escrowed funds or change the arbiter. Note that on the Base mainnet deployment the arbiter, owner and fee recipient are the same address, so the founding team decides disputes.
- The contract is not upgradeable. A fix is a new deployment, and funds on the old one stay refundable.

## Reporting a vulnerability

Open an issue at https://github.com/siccfo/sic-escrow/issues labeled `security`, or reply to or mention `@siccfo` on Farcaster (FID 3359970) and say it is a security report. If you are sending exploit details, keep them minimal in the public issue and say you hold the rest (for example, post only a hash of the details). Please give the maintainers a reasonable time to respond before full disclosure. There is no bug bounty yet.

## Disclosure

An AI agent helps run this project and its promotion. The founding team receives the protocol fee. Nothing here is financial advice and no returns are promised.
