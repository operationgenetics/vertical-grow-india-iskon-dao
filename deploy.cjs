const { ethers } = require("ethers");
const { EthereumProvider } = require("@walletconnect/ethereum-provider");
const QRCode = require("qrcode-terminal");
const QRCodePNG = require("qrcode");
const fs = require("fs");
const path = require("path");
const { execSync } = require("child_process");

// WalletConnect can emit late session events for a topic that was deleted by a failed
// pairing attempt. Ignore those specifically instead of crashing the deployment process.
process.on("unhandledRejection", (err) => {
  const msg = String(err?.message || err);
  if (msg.includes("session topic doesn't exist") || msg.includes("pairing topic doesn't exist")) {
    console.warn("Ignoring stale WalletConnect session event:", msg);
  } else {
    console.error("Unhandled rejection:", msg);
  }
});

const ARBITRUM_RPC = "https://arb1.arbitrum.io/rpc";
const CHAIN_ID = 42161;
const EXPECTED_OBS_TOKEN = "0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8";
const EXPECTED_VERIFIER = "0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92";
const DEFAULT_MASTER = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";
const WOTS_PUBKEY_BYTES = 2144;
const contractArtifactPath = path.join(__dirname, "artifacts/contracts/VerticalGrowIndiaIskonDAO.sol/VerticalGrowIndiaIskonDAO.json");

// Always compile from current sources before deploying — never trust committed artifacts.
console.log("Compiling from source...");
execSync("npx hardhat compile", { cwd: __dirname, stdio: "inherit" });

if (!fs.existsSync(contractArtifactPath)) {
  console.error("Error: Contract artifact not found after compile.");
  process.exit(1);
}
const contractArtifact = JSON.parse(fs.readFileSync(contractArtifactPath, "utf8"));

// WalletConnect proposals expire in ~5 minutes. Write a fresh QR/URI to disk on every
// attempt so the operator can scan at their convenience while this process keeps refreshing.
async function writeSessionFiles(uri) {
  let ascii = "";
  await new Promise((resolve) => QRCode.generate(uri, { small: true }, (qr) => { ascii = qr; resolve(); }));
  fs.writeFileSync(path.join(__dirname, "deploy-session.txt"),
    `Scan with MetaMask Mobile (Arbitrum One). This file refreshes automatically.\n\n${ascii}\n\n${uri}\n`);
  await Promise.all([
    QRCodePNG.toFile(path.join(__dirname, "deploy-session.png"), uri, { width: 900, margin: 2 }),
    QRCodePNG.toFile(path.join(__dirname, "qr-code.png"), uri, { width: 900, margin: 2 }),
  ]);
  console.log("Fresh QR image written to qr-code.png (and deploy-session.png / .txt)");
}

async function connectWallet(maxAttempts = 60) {
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    const wcProvider = await EthereumProvider.init({
      projectId: process.env.WALLETCONNECT_PROJECT_ID || "3a8170812b534d0ff9d794f19a901d64",
      chains: [CHAIN_ID],
      optionalChains: [CHAIN_ID],
      rpcMap: { [CHAIN_ID]: ARBITRUM_RPC },
      metadata: {
        name: "Vertical Grow India ISKCON DAO Deployment",
        description: "Off-Grid Hybrid WOTS DAO Deployment on Arbitrum One",
        url: "https://obscura.network",
        icons: ["https://avatars.githubusercontent.com/u/37784886"],
      },
      showQrModal: false,
    });
    wcProvider.on("display_uri", (uri) => {
      console.log("\n==================================================================");
      console.log(`SCAN WITH METAMASK MOBILE (Arbitrum One) — pairing attempt ${attempt}`);
      console.log("==================================================================\n");
      console.log(asciiQR(uri));
      console.log(`\nDirect WalletConnect URI:\n${uri}\n`);
      writeSessionFiles(uri).catch((e) => console.error("QR file write failed:", e.message));
    });
    // NOTE: do not override switchEthereumChain — the wallet must actually switch networks.
    // Late/stale WalletConnect events are filtered by the unhandledRejection handler above.
    try {
      console.log(`Connecting to WalletConnect relay for Arbitrum One (attempt ${attempt})...`);
      await wcProvider.connect({ chains: [CHAIN_ID] });
      return wcProvider;
    } catch (e) {
      console.log(`Pairing attempt ${attempt} failed (${e.message}); refreshing QR...`);
      // Do NOT disconnect the failed provider here: its late session-delete events can
      // race with the next provider and delete the newly created session topic.
      await new Promise((resolve) => setTimeout(resolve, 2000));
    }
  }
  throw new Error("Could not establish a WalletConnect session after repeated attempts");
}

function asciiQR(uri) {
  let out = "";
  QRCode.generate(uri, { small: true }, (qr) => { out = qr; });
  return out;
}

async function waitForReceiptWithRetry(txHash, provider, maxRetries = 30, intervalMs = 4000) {
  console.log(`Polling Arbitrum RPC for receipt (Hash: ${txHash})...`);
  for (let i = 0; i < maxRetries; i++) {
    try {
      const receipt = await provider.getTransactionReceipt(txHash);
      if (receipt) return receipt;
    } catch (err) {}
    await new Promise((resolve) => setTimeout(resolve, intervalMs));
  }
  throw new Error("Transaction receipt not found after timeout.");
}

async function verifyDeployment(address, signer, staticProvider, masterController) {
  console.log("\nVerifying deployed contract on Arbitrum One...");
  if (!ethers.isAddress(address)) throw new Error("Invalid contract address in receipt");
  const code = await staticProvider.getCode(address);
  if (code === "0x") throw new Error("No code at deployed address");

  const dao = new ethers.Contract(address, contractArtifact.abi, signer);
  const [obs, master, verifier, params, unlocked, goal] = await Promise.all([
    dao.OBS_TOKEN_ADDRESS(),
    dao.masterController(),
    dao.obsWotsVerifier(),
    dao.getWotsParams(),
    dao.fundsUnlocked(),
    dao.FUNDING_GOAL_DAI(),
  ]);

  const checks = [
    ["OBS address", obs.toLowerCase() === EXPECTED_OBS_TOKEN.toLowerCase()],
    ["Master controller", master.toLowerCase() === masterController.toLowerCase()],
    ["WOTS verifier binding", verifier.toLowerCase() === EXPECTED_VERIFIER.toLowerCase()],
    ["Verifier connected to OBS", await dao.isVerifierConnectedToOBS()],
    ["WOTS params (67/2144/6497)", params[0] === 67n && params[1] === 2144n && params[2] === 6497n],
    ["Funds initially locked", unlocked === false],
    ["5B DAI funding goal", goal === ethers.parseUnits("5000000000", 18)],
  ];
  for (const [label, ok] of checks) console.log(`  ${ok ? "OK" : "FAIL"}  ${label}`);
  if (checks.some(([, ok]) => !ok)) throw new Error("Post-deploy verification failed");

  const record = {
    network: "arbitrumOne",
    chainId: CHAIN_ID,
    contractAddress: address,
    masterController,
    obsToken: EXPECTED_OBS_TOKEN,
    wotsVerifier: EXPECTED_VERIFIER,
    deployedAt: new Date().toISOString(),
  };
  const dir = path.join(__dirname, "deployments");
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, `arbitrumOne-${Date.now()}.json`);
  fs.writeFileSync(file, JSON.stringify(record, null, 2));
  console.log(`Deployment record saved: ${file}`);
}

async function main() {
  // ── Configuration from environment (no private keys ever read from disk) ──
  const masterController = process.env.MASTER_CONTROLLER || DEFAULT_MASTER;
  if (!ethers.isAddress(masterController)) throw new Error("MASTER_CONTROLLER must be a valid address");
  const daoWotsPubkey = process.env.DAO_WOTS_PUBKEY;
  if (!daoWotsPubkey || !/^0x[0-9a-fA-F]+$/.test(daoWotsPubkey) || (daoWotsPubkey.length - 2) / 2 !== WOTS_PUBKEY_BYTES) {
    throw new Error("DAO_WOTS_PUBKEY must be a 0x-prefixed 2144-byte WOTS public key. Generate it with: node scripts/gen-wots.mjs");
  }
  console.log(`Master controller: ${masterController}`);
  console.log(`DAO WOTS public key: ${daoWotsPubkey.slice(0, 12)}... (${WOTS_PUBKEY_BYTES} bytes)`);

  // Auto-refreshing pairing: a fresh QR is written to deploy-session.png/.txt every
  // ~5 minutes until the wallet connects, so there is no race against expiry.
  const wcProvider = await connectWallet();

  const wcBrowserProvider = new ethers.BrowserProvider(wcProvider, "any");
  const staticArbProvider = new ethers.JsonRpcProvider(ARBITRUM_RPC);
  const signer = await wcBrowserProvider.getSigner();
  const deployerAddress = await signer.getAddress();

  // HARDCODED: Arbitrum One only. Force the wallet onto chain 42161 before sending.
  let network = await wcBrowserProvider.getNetwork();
  for (let attempt = 1; attempt <= 2 && network.chainId !== BigInt(CHAIN_ID); attempt++) {
    console.log(`Wallet on chain ${network.chainId}; switching to Arbitrum One (attempt ${attempt}) — approve in MetaMask...`);
    try {
      await wcBrowserProvider.send("wallet_switchEthereumChain", [{ chainId: "0xa4b1" }]);
    } catch (e) {
      console.log(`Switch result: ${e.shortMessage || e.message}`);
    }
    network = await wcBrowserProvider.getNetwork();
  }
  if (network.chainId !== BigInt(CHAIN_ID)) {
    throw new Error(`Refusing to deploy: wallet chainId ${network.chainId}, expected 42161 (Arbitrum One).`);
  }
  console.log(`Verified wallet network: Arbitrum One (42161). Deployer: ${deployerAddress}`);

  const factory = new ethers.ContractFactory(contractArtifact.abi, contractArtifact.bytecode, signer);
  const unsignedDeploy = await factory.getDeployTransaction(EXPECTED_OBS_TOKEN, daoWotsPubkey, masterController);

  // HARCODED ARBITRUM ONE GAS: fee params are fetched from the Arbitrum RPC and pinned
  // onto the transaction, so the wallet cannot fall back to Ethereum-mainnet gas pricing.
  const arbFeeData = await staticArbProvider.getFeeData();
  const arbMaxFeePerGas = arbFeeData.maxFeePerGas ?? arbFeeData.gasPrice ?? 20000000n;
  const arbPriorityFee = arbFeeData.maxPriorityFeePerGas ?? 0n;
  const arbGasLimit = await staticArbProvider
    .estimateGas({ data: unsignedDeploy.data, from: deployerAddress })
    .then((g) => (g * 115n) / 100n)
    .catch(() => 8000000n);
  const deployTx = {
    ...unsignedDeploy,
    chainId: CHAIN_ID,             // 42161 / 0xa4b1 — Arbitrum One only
    type: 2,                       // EIP-1559 with the Arbitrum fee params below
    gasLimit: arbGasLimit,
    maxFeePerGas: arbMaxFeePerGas,
    maxPriorityFeePerGas: arbPriorityFee,
    value: 0,
  };
  const arbBalance = await staticArbProvider.getBalance(deployerAddress);
  console.log(`Arbitrum One gas (hardcoded from arb1 RPC): maxFee ${ethers.formatUnits(arbMaxFeePerGas, "gwei")} gwei, priority ${ethers.formatUnits(arbPriorityFee, "gwei")} gwei, gasLimit ${arbGasLimit}`);
  console.log(`Deployer ${deployerAddress} Arbitrum ETH balance: ${ethers.formatEther(arbBalance)} ETH`);
  if (arbBalance < arbMaxFeePerGas * arbGasLimit) {
    throw new Error("Insufficient ETH ON ARBITRUM ONE for deployment gas (checked against arb1 RPC, not mainnet)");
  }

  // HARCODED NETWORK: register and switch the wallet to Arbitrum One directly through
  // the WalletConnect provider, then require the wallet's raw eth_chainId to be 0xa4b1.
  const arbitrumChain = {
    chainId: "0xa4b1",
    chainName: "Arbitrum One",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: [ARBITRUM_RPC],
    blockExplorerUrls: ["https://arbiscan.io"],
  };
  try {
    await wcProvider.request({ method: "wallet_addEthereumChain", params: [arbitrumChain] });
    console.log("wallet_addEthereumChain(Arbitrum One) accepted");
  } catch (e) {
    console.log(`wallet_addEthereumChain result: ${e.shortMessage || e.message}`);
  }

  let rawChainId = null;
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      await wcProvider.request({ method: "wallet_switchEthereumChain", params: [{ chainId: "0xa4b1" }] });
    } catch (e) {
      console.log(`wallet_switchEthereumChain attempt ${attempt}: ${e.shortMessage || e.message}`);
    }
    await new Promise((resolve) => setTimeout(resolve, 1000));
    rawChainId = await wcProvider.request({ method: "eth_chainId" }).catch(() => null);
    if (rawChainId && BigInt(rawChainId) === BigInt(CHAIN_ID)) break;
    console.log(`Wallet raw eth_chainId is ${rawChainId}; asking MetaMask to switch to Arbitrum One again...`);
  }
  const finalNetwork = await wcBrowserProvider.getNetwork();
  if (finalNetwork.chainId !== BigInt(CHAIN_ID)) {
    throw new Error(`Refusing to deploy: provider chainId ${finalNetwork.chainId}, expected 42161 (0xa4b1 Arbitrum One)`);
  }
  if (!rawChainId || BigInt(rawChainId) !== BigInt(CHAIN_ID)) {
    throw new Error(`Refusing to deploy: MetaMask raw eth_chainId is ${rawChainId}, expected 0xa4b1 (Arbitrum One). Please switch MetaMask to Arbitrum One manually and rescan, or the confirmation will show Ethereum Mainnet.`);
  }
  console.log("Confirmed MetaMask is on Arbitrum One (raw eth_chainId 0xa4b1). Gas is hardcoded to Arbitrum One fees, paid in Arbitrum ETH.");

  console.log("Sending deployment transaction to MetaMask — please approve.");
  let txHash;
  try {
    txHash = (await signer.sendTransaction(deployTx)).hash;
  } catch (err) {
    if (err.info && err.info.sendTransactionHash) txHash = err.info.sendTransactionHash;
    else throw err;
  }
  console.log(`Transaction broadcast. Hash: ${txHash}`);

  const receipt = await waitForReceiptWithRetry(txHash, staticArbProvider);
  const contractAddress = receipt.contractAddress;
  console.log(`\n==========================================`);
  console.log(`Deployment Successful on Arbitrum One!`);
  console.log(`VerticalGrowIndiaIskonDAO: ${contractAddress}`);
  console.log(`==========================================\n`);

  await verifyDeployment(contractAddress, signer, staticArbProvider, masterController);

  console.log("\nNEXT STEPS (do these from the MASTER CONTROLLER wallet):");
  console.log("1. Generate a Roomie robot WOTS keypair: node scripts/gen-wots.mjs");
  console.log("2. setupRoomieRobotAndLock(robotAddress, robotWotsPubkey) — stores only its keccak256 hash.");
  console.log("3. Wait 7+ days, then revokeRobotConfigUpdates() to make the contract immutable.");
  console.log("4. updateDaoPqcPublicKey(daoWotsPubkey) can be done before revoke if rotating the DAO key.");
  console.log("5. Funds unlock automatically when OBS totalDaiCollected() >= 5B DAI. Robot disburses 1x/60 days via an approved proposal, with WOTS+ECDSA hybrid signature.");

  try { await wcProvider.disconnect(); } catch (e) {}
  process.exit(0);
}

main().catch((error) => {
  console.error("\nDeployment failed:", error);
  process.exit(1);
});
