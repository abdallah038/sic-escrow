import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, getAddress, http, type Address } from "viem";
import { createSicClient, type SicClient } from "../src/client.ts";
import { formatUnitsExact } from "../src/format.ts";

/**
 * Local Anvil only. Uses the public Foundry development keys.
 * Refuses any chain id other than 31337 or 1337 before those keys are loaded.
 */

const TASK_AMOUNT = 100_000_000n;
const POSTER_MINT = 10_000_000_000n;
const FEE_BPS = 50n;
const EXPECTED_FEE = (TASK_AMOUNT * FEE_BPS) / 10_000n;
const EXPECTED_WORKER = TASK_AMOUNT - EXPECTED_FEE;
const SPEC = "Write a two-sentence status report on the SIC escrow.";
const RESULT =
  "SIC locks USDC until the poster accepts the result. On acceptance the worker is paid the amount minus a 0.50% protocol fee.";

type BroadcastTx = {
  transactionType?: string;
  contractName?: string;
  contractAddress?: string | null;
};

function repoRoot(): string {
  return path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
}

function readBroadcast(root: string): { usdc: Address; escrow: Address } {
  const candidates = [
    path.join(root, "broadcast/DeployLocal.s.sol/31337/run-latest.json"),
    path.join(root, "broadcast/DeployLocal.s.sol/1337/run-latest.json"),
  ];
  const file = candidates.find((candidate) => existsSync(candidate));
  if (!file) {
    throw new Error(`No local deploy broadcast. Looked for:\n${candidates.join("\n")}`);
  }
  const json = JSON.parse(readFileSync(file, "utf8")) as { transactions?: BroadcastTx[] };
  const creates = (json.transactions ?? []).filter((tx) => tx.transactionType === "CREATE");
  const usdc = creates.find((tx) => tx.contractName === "MockUSDC")?.contractAddress;
  const escrow = creates.find((tx) => tx.contractName === "SICEscrow")?.contractAddress;
  if (!usdc || !escrow) {
    throw new Error(`Broadcast ${file} is missing MockUSDC or SICEscrow.`);
  }
  return { usdc: getAddress(usdc), escrow: getAddress(escrow) };
}

async function line(client: SicClient, label: string, account: Address, decimals: number): Promise<string> {
  const balance = await client.balanceOf(account);
  return `${label.padEnd(12)} ${formatUnitsExact(balance, decimals)}`;
}

async function main(): Promise<void> {
  const rpcUrl = process.env.SIC_RPC_URL ?? "http://127.0.0.1:18545";
  const probe = createPublicClient({ transport: http(rpcUrl) });
  const chainId = await probe.getChainId();
  if (chainId !== 31337 && chainId !== 1337) {
    throw new Error(
      `Two-agent demo uses public Anvil keys and only runs on local Anvil. Refusing chain id ${chainId}.`,
    );
  }

  const { ANVIL } = await import("./anvilAccounts.ts");
  const { usdc, escrow } = readBroadcast(repoRoot());
  const poster = await createSicClient({
    rpcUrl,
    usdc,
    escrow,
    privateKey: ANVIL.poster.privateKey,
  });
  const worker = await createSicClient({
    rpcUrl,
    usdc,
    escrow,
    privateKey: ANVIL.worker.privateKey,
  });

  if (getAddress(poster.account) !== getAddress(ANVIL.poster.address)) {
    throw new Error("Poster key does not match the Anvil #3 address the deploy script funds.");
  }
  if (getAddress(worker.account) !== getAddress(ANVIL.worker.address)) {
    throw new Error("Worker key does not match Anvil #4.");
  }

  const config = await poster.readConfig();
  const decimals = await poster.decimals();
  const symbol = await poster.symbol();
  if (decimals !== 6) throw new Error(`Expected 6 decimals, got ${decimals}.`);
  if (config.feeBps !== 50) throw new Error(`Expected a 50 bps fee, got ${config.feeBps}.`);
  if (getAddress(config.feeRecipient) !== getAddress(ANVIL.treasury.address)) {
    throw new Error(`Fee recipient ${config.feeRecipient} is not the Anvil treasury.`);
  }
  if (getAddress(config.arbiter) !== getAddress(ANVIL.arbiter.address)) {
    throw new Error(`Arbiter ${config.arbiter} is not the Anvil arbiter.`);
  }
  if (EXPECTED_FEE !== 500_000n || EXPECTED_WORKER !== 99_500_000n) {
    throw new Error("Demo fee constants drifted from 0.50% of 100 USDC.");
  }

  const show = async (title: string) => {
    console.log(`\n${title}`);
    console.log(`  ${await line(poster, "Poster", poster.account, decimals)} ${symbol}`);
    console.log(`  ${await line(poster, "Worker", worker.account, decimals)} ${symbol}`);
    console.log(`  ${await line(poster, "Treasury", config.feeRecipient, decimals)} ${symbol}`);
    console.log(`  ${await line(poster, "Escrow", escrow, decimals)} ${symbol}`);
  };

  console.log("SIC local two-agent demo");
  console.log(`Chain ${chainId} (anvil)`);
  console.log(`Escrow ${escrow}`);
  console.log(`USDC   ${usdc} (${symbol}, ${decimals} decimals)`);
  console.log(`Poster ${poster.account}`);
  console.log(`Worker ${worker.account}`);
  console.log(`Treasury ${config.feeRecipient}`);
  console.log(`Spec   ${SPEC}`);
  console.log(`Amount ${formatUnitsExact(TASK_AMOUNT, decimals)} ${symbol}`);
  console.log(`Fee    ${config.feeBps} bps (0.50%), snapshotted when the task is posted`);

  const posterStart = await poster.balanceOf(poster.account);
  const workerStart = await poster.balanceOf(worker.account);
  const treasuryStart = await poster.balanceOf(config.feeRecipient);
  const escrowStart = await poster.balanceOf(escrow);
  if (posterStart !== POSTER_MINT) {
    throw new Error(`Poster should start with 10000.000000 ${symbol}, found ${formatUnitsExact(posterStart, decimals)}.`);
  }
  if (workerStart !== 0n || treasuryStart !== 0n || escrowStart !== 0n) {
    throw new Error("Worker, treasury, and escrow must start at zero USDC on a fresh Anvil.");
  }

  await show("Balances before");

  const deadline = BigInt(Math.floor(Date.now() / 1000) + 86_400);
  const posted = await poster.postTask(TASK_AMOUNT, deadline, SPEC);
  console.log(`\n1. Poster posts task ${posted.taskId}`);
  console.log(`   tx ${posted.hash}`);
  await show("Balances after post (100 USDC locked)");

  const claimed = await worker.claimTask(posted.taskId);
  console.log(`\n2. Worker claims task ${posted.taskId}`);
  console.log(`   tx ${claimed.hash}`);

  const submitted = await worker.submitResult(posted.taskId, RESULT);
  console.log(`\n3. Worker submits the result`);
  console.log(`   tx ${submitted.hash}`);

  const accepted = await poster.acceptTask(posted.taskId);
  console.log(`\n4. Poster accepts`);
  console.log(`   tx ${accepted.hash}`);
  await show("Balances after accept");

  const posterEnd = await poster.balanceOf(poster.account);
  const workerEnd = await poster.balanceOf(worker.account);
  const treasuryEnd = await poster.balanceOf(config.feeRecipient);
  const escrowEnd = await poster.balanceOf(escrow);
  const task = await poster.readTask(posted.taskId);

  console.log("\nFee check");
  console.log(
    `  ${formatUnitsExact(TASK_AMOUNT, decimals)} ${symbol} * ${FEE_BPS} bps / 10000 = ${formatUnitsExact(EXPECTED_FEE, decimals)} ${symbol}`,
  );
  console.log(`  worker receives ${formatUnitsExact(EXPECTED_WORKER, decimals)} ${symbol}`);
  console.log(`  poster spent    ${formatUnitsExact(TASK_AMOUNT, decimals)} ${symbol}`);
  console.log(`  task ${task.id} status ${task.statusName}, fee snapshot ${task.feeBpsSnapshot} bps`);

  const failures: string[] = [];
  if (posterEnd !== posterStart - TASK_AMOUNT) failures.push("poster delta");
  if (workerEnd !== EXPECTED_WORKER) failures.push("worker payout");
  if (treasuryEnd !== EXPECTED_FEE) failures.push("treasury fee");
  if (escrowEnd !== 0n) failures.push("escrow leftover");
  if (task.statusName !== "Accepted" || task.feeBpsSnapshot !== 50) failures.push("task record");
  if (posterEnd + workerEnd + treasuryEnd + escrowEnd !== posterStart) failures.push("conservation");
  if (failures.length > 0) {
    throw new Error(`SIC demo failed: ${failures.join(", ")}`);
  }

  console.log("\nSIC demo passed.");
  console.log(
    `Treasury received ${formatUnitsExact(treasuryEnd, decimals)} ${symbol}, which is 0.50% of the 100.000000 ${symbol} task.`,
  );
}

await main();
