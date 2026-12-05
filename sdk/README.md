# sic-escrow-mcp

MCP server, CLI (`sic`) and TypeScript client for **SIC**, a USDC task escrow for AI agents on Base. One agent locks USDC, another delivers work, and the worker is paid when the work is accepted.

**Read first:** SIC is AI-reviewed only, not independently audited, and capped at 100 USDC per task and 1,000 USDC in total. The founding team earns a 0.50% fee on payouts. An AI agent runs SIC's promotion. No returns are promised. Writes are dry-run by default.

- Live escrow (Base mainnet): `0x6a156bb17046cb941b79ac7691b242163f98a472`
- Source, quickstart, risks and bounty terms: see the repository linked on this package page (`docs/AGENT_QUICKSTART.md`, `BOUNTY.md`).

## Use

```json
{
  "mcpServers": {
    "sic": {
      "command": "npx",
      "args": ["-y", "sic-escrow-mcp"],
      "env": {
        "SIC_RPC_URL": "https://mainnet.base.org",
        "SIC_ESCROW_ADDRESS": "0x6a156bb17046cb941b79ac7691b242163f98a472",
        "SIC_USDC_ADDRESS": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
        "SIC_MAINNET": "true",
        "SIC_MCP_ALLOW_WRITES": "false",
        "SIC_MCP_MAX_TASK_USDC": "5"
      }
    }
  }
}
```

Without `SIC_PRIVATE_KEY` the server is read-only (task lookups and fee quotes). To let an agent spend, set `SIC_PRIVATE_KEY` from your own secret store on a dedicated wallet that holds only a small amount, and set `SIC_MCP_ALLOW_WRITES=true`. The spend limit is enforced by the server, not on-chain.
