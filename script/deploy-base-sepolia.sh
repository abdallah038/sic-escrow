#!/usr/bin/env bash
# Deploy SICEscrow to Base.
# Default: Base Sepolia (testnet). Mainnet requires SIC_NETWORK=base-mainnet and
# SIC_MAINNET_CONFIRM=deploy-base-mainnet. Does not deploy a mintable mock.
# Does not print PRIVATE_KEY. Does nothing unless the required env vars are set.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ -d "${HOME}/.foundry/bin" ]]; then
  export PATH="${HOME}/.foundry/bin:${PATH}"
fi

if [[ -f .env ]]; then
  set -a
  # shellcheck disable=SC1091
  source .env
  set +a
fi

: "${PRIVATE_KEY:?Set PRIVATE_KEY in the environment. Do not commit it. See .env.example.}"
: "${USDC_ADDRESS:?Set USDC_ADDRESS. See .env.example.}"
: "${FEE_RECIPIENT:?Set FEE_RECIPIENT}"
: "${ARBITER:?Set ARBITER}"

SIC_NETWORK="${SIC_NETWORK:-base-sepolia}"
MAINNET_USDC="0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"

case "${SIC_NETWORK}" in
  base-sepolia)
    : "${BASE_SEPOLIA_RPC_URL:?Set BASE_SEPOLIA_RPC_URL}"
    if [[ "${USDC_ADDRESS,,}" == "${MAINNET_USDC}" ]]; then
      echo "USDC_ADDRESS is Base mainnet USDC. The default path is Base Sepolia. Set SIC_NETWORK=base-mainnet to deploy there." >&2
      exit 1
    fi
    export SIC_MAINNET=false
    RPC="${BASE_SEPOLIA_RPC_URL}"
    echo "Deploying SICEscrow to Base Sepolia (chain 84532). mainnetEnabled=false. No mock token."
    ;;
  base-mainnet)
    if [[ "${SIC_MAINNET_CONFIRM:-}" != "deploy-base-mainnet" ]]; then
      echo "Refusing Base mainnet deploy. Set SIC_MAINNET_CONFIRM=deploy-base-mainnet after an independent audit and a fresh check of Circle's USDC address." >&2
      exit 1
    fi
    : "${BASE_MAINNET_RPC_URL:?Set BASE_MAINNET_RPC_URL}"
    if [[ "${USDC_ADDRESS,,}" != "${MAINNET_USDC}" ]]; then
      echo "USDC_ADDRESS must be Circle Base mainnet USDC 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913." >&2
      echo "Re-read https://developers.circle.com/stablecoins/usdc-contract-addresses before deploying." >&2
      exit 1
    fi
    export SIC_MAINNET=true
    RPC="${BASE_MAINNET_RPC_URL}"
    echo "Deploying SICEscrow to Base mainnet (chain 8453). mainnetEnabled=true. This build is not audited. Real USDC."
    ;;
  *)
    echo "SIC_NETWORK must be base-sepolia (default) or base-mainnet." >&2
    exit 1
    ;;
esac

forge script script/DeployBaseSepolia.s.sol:DeployBaseSepolia \
  --rpc-url "${RPC}" \
  --broadcast \
  --non-interactive
