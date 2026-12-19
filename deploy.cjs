const { ethers } = require("ethers");
const { EthereumProvider } = require("@walletconnect/ethereum-provider");
const QRCode = require("qrcode-terminal");
const fs = require("fs");
const path = require("path");

const ARBITRUM_RPC = "https://arb1.arbitrum.io/rpc";
const contractArtifactPath = path.join(__dirname, "artifacts/contracts/VerticalGrowIndiaIskonDAO.sol/VerticalGrowIndiaIskonDAO.json");

if (!fs.existsSync(contractArtifactPath)) {
    console.error("Error: Contract artifact not found. Please run 'npx hardhat compile' first.");
    process.exit(1);
}
const contractArtifact = JSON.parse(fs.readFileSync(contractArtifactPath, "utf8"));

async function waitForReceiptWithRetry(txHash, provider, maxRetries = 30, intervalMs = 4000) {
    console.log(`Polling Arbitrum RPC for receipt (Hash: ${txHash})...`);
    for (let i = 0; i < maxRetries; i++) {
        try {
            const receipt = await provider.getTransactionReceipt(txHash);
            if (receipt) {
                return receipt;
            }
        } catch (err) {}
        await new Promise((resolve) => setTimeout(resolve, intervalMs));
    }
    throw new Error(`Transaction receipt not found after timeout.`);
}

async function main() {
    console.log("Initializing WalletConnect session for Arbitrum One...");

    const wcProvider = await EthereumProvider.init({
        projectId: "3a8170812b534d0ff9d794f19a901d64",
        chains: [42161],
        optionalChains: [42161],
        rpcMap: {
            42161: ARBITRUM_RPC
        },
        metadata: {
            name: "Vertical Grow India ISKCON DAO Deployment",
            description: "Off-Grid PQC DAO Deployment on Arbitrum One",
            url: "https://obscura.network",
            icons: ["https://avatars.githubusercontent.com/u/37784886"]
        },
        showQrModal: false
    });

    wcProvider.on("display_uri", (uri) => {
        console.log("\n==================================================================");
        console.log("SCAN THIS QR CODE IN METAMASK MOBILE (Ensure network is Arbitrum One)");
        console.log("==================================================================\n");
        QRCode.generate(uri, { small: true }, (qr) => {
            console.log(qr);
        });
        console.log(`\nDirect WalletConnect URI Link:\n${uri}\n`);
    });

    // Workaround for @walletconnect/ethereum-provider@2.23.10 Node crash:
    // on wallet chainChanged it calls switchEthereumChain() before rpcProviders exist
    // ("Cannot read properties of undefined (reading 'request')"). No-op it; we switch
    // chains explicitly below with a proper EIP-1193 request and verify chainId.
    wcProvider.switchEthereumChain = async () => null;

    console.log("Connecting to WalletConnect relay network for Arbitrum One (chainId 42161)...");
    await wcProvider.connect({ chains: [42161] });

    const wcBrowserProvider = new ethers.BrowserProvider(wcProvider, "any");
    const staticArbProvider = new ethers.JsonRpcProvider(ARBITRUM_RPC);

    const signer = await wcBrowserProvider.getSigner();
    const deployerAddress = await signer.getAddress();

    // HARDCODED: Arbitrum One only. Force the wallet to switch to Arbitrum One
    // (chainId 42161 / 0xa4b1) BEFORE anything is sent, so the transaction and its
    // gas fees are priced on Arbitrum One -- never on Ethereum/other chains.
    // Retry loop: approve the "Switch network" popup in MetaMask if it appears.
    let network = await wcBrowserProvider.getNetwork();
    for (let attempt = 1; attempt <= 2 && network.chainId !== 42161n; attempt++) {
        console.log(`Wallet on chain ${network.chainId}; HARDCODED switch to Arbitrum One (42161 / 0xa4b1), attempt ${attempt} -- approve the network switch in MetaMask...`);
        try {
            await wcBrowserProvider.send("wallet_switchEthereumChain", [{ chainId: "0xa4b1" }]);
        } catch (e) {
            console.log(`Switch request result: ${e.shortMessage || e.message}`);
        }
        network = await wcBrowserProvider.getNetwork();
    }
    if (network.chainId !== 42161n) {
        throw new Error(`Refusing to deploy: wallet chainId is ${network.chainId}, expected 42161 (Arbitrum One). Switch MetaMask to Arbitrum One and rescan.`);
    }
    console.log(`Verified wallet network: Arbitrum One (42161) -- all gas fees below are Arbitrum One fees`);

    console.log(`\nSuccessfully Connected Wallet: ${deployerAddress}`);

    const factory = new ethers.ContractFactory(
        contractArtifact.abi,
        contractArtifact.bytecode,
        signer
    );

    // ── No manual entry needed: all hardcoded addresses are inside the contract ──
    // OBS token (vault + bonding curve) at 0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8 – hardcoded in contract
    // PQC WOTS verifier at 0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92 – hardcoded in contract (matches OBS.WOTS_VERIFIER())
    // MASTER_CONTROLLER_WALLET at 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e – hardcoded in contract
    // Just ensure correct file path (artifacts/contracts/VerticalGrowIndiaIskonDAO.sol/VerticalGrowIndiaIskonDAO.json) and sign with MetaMask via WalletConnect.
    const vaultTokenArg = "0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8"; // OBS token = vault + bonding curve
    const initialDaoPqcKey = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; // placeholder PQC key (32 bytes) – update later via setupRoomieRobotAndLock when Roomie MCU hardware arrives; biometric never on-chain, only pubkey

    console.log("Preparing deployment transaction with fixed constructor arguments...");
    console.log(`  OBS_TOKEN (vault+bonding curve): ${vaultTokenArg} (hardcoded)`);
    console.log(`  MASTER_CONTROLLER: 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e (hardcoded, can call setupRoomieRobotAndLock immediately after deploy)`);
    console.log(`  Initial DAO PQC placeholder: ${initialDaoPqcKey} (updatable until revokeRobotConfigUpdates)`);
    
    // Arbitrum One ONLY: gas limit + fees derived live from the Arbitrum RPC
    // (no hardcoded/custom gwei rates, no other chain's fee schedule).
    // chainId pinned to 42161 = Arbitrum One (the ONLY target chain for this deploy)
    let deployTx = await factory.getDeployTransaction(vaultTokenArg, initialDaoPqcKey, { chainId: 42161 });
    const arbFeeData = await staticArbProvider.getFeeData();
    const arbGasLimit = await staticArbProvider
        .estimateGas({ data: deployTx.data, from: deployerAddress })
        .then((g) => (g * 115n) / 100n)
        .catch(() => 7000000n);
    const arbMaxFeePerGas = arbFeeData.maxFeePerGas ? arbFeeData.maxFeePerGas * 2n : undefined;
    // No fee overrides: MetaMask estimates/picks Arbitrum One fees itself for the popup.
    // (reference Arbitrum feeData logged below only; gasLimit still from Arbitrum estimate x1.15)
    deployTx = await factory.getDeployTransaction(vaultTokenArg, initialDaoPqcKey, {
        chainId: 42161,
        value: 0,
        gasLimit: arbGasLimit
    });
    console.log(`Arbitrum One only: gasLimit ${arbGasLimit} (Arbitrum estimate x1.15), fees = MetaMask Arbitrum suggestion (reference: Arbitrum RPC maxFee ${arbFeeData.maxFeePerGas ? ethers.formatUnits(arbFeeData.maxFeePerGas, "gwei") + " gwei" : "n/a"}, cap 2x = ${arbMaxFeePerGas ? ethers.formatUnits(arbMaxFeePerGas, "gwei") + " gwei" : "n/a"})`);

    // Final guard (HARDCODED Arbitrum One): force switch again right before sending,
    // then verify via getNetwork() (reliable; raw wcProvider eth_chainId routing is flaky).
    try {
        await wcBrowserProvider.send("wallet_switchEthereumChain", [{ chainId: "0xa4b1" }]);
    } catch (e) {
        console.log(`Pre-send switch result: ${e.shortMessage || e.message}`);
    }
    const finalNetwork = await wcBrowserProvider.getNetwork();
    if (finalNetwork.chainId !== 42161n) {
        throw new Error(`Refusing to deploy: wallet chainId is ${finalNetwork.chainId}, expected 42161 (0xa4b1 Arbitrum One).`);
    }
    const arbBlock = await staticArbProvider.getBlockNumber();
    console.log(`Confirmed: wallet chainId 42161 (Arbitrum One), Arbitrum RPC block ${arbBlock}`);

    console.log("Sending deployment transaction to MetaMask mobile... Please approve in your wallet.");
    
    let txHash;
    try {
        const txResponse = await signer.sendTransaction(deployTx);
        txHash = txResponse.hash;
    } catch (err) {
        if (err.info && err.info.sendTransactionHash) {
            txHash = err.info.sendTransactionHash;
        } else {
            throw err;
        }
    }

    console.log(`\nTransaction Broadcasted! Hash: ${txHash}`);
    console.log("Waiting for block confirmation directly on Arbitrum One RPC...");

    const receipt = await waitForReceiptWithRetry(txHash, staticArbProvider);
    const contractAddress = receipt.contractAddress;

    console.log(`\n==========================================`);
    console.log(`Deployment Successful on Arbitrum One!`);
    console.log(`VerticalGrowIndiaIskonDAO Address: ${contractAddress}`);
    console.log(`==========================================\n`);
    console.log(`NEXT STEPS (off-grid, fully on-chain, no extra config needed):`);
    console.log(`1. Immediately call setupRoomieRobotAndLock(roomieAddress, pqcPubKey) from MASTER_CONTROLLER_WALLET (0xaF570ce3b32D765b1236635B0f541a7487A1fB8e) – can use placeholder now.`);
    console.log(`2. When Roomie humanoid + hybrid PQC MCU arrives: call setupRoomieRobotAndLock(realRobot, realPqcPubKey) again from same wallet to update (biometric stays on MCU, only pubkey on-chain).`);
    console.log(`3. Then call revokeRobotConfigUpdates() from same wallet to make entire contract immutable.`);
    console.log(`4. DAO holds OBS vault; funds auto-unlock when OBS bonding curve hits 5B DAI (totalDaiCollected on new OBS, legacy totalRaisedDAI fallback). Robots enforce 60-day timeout (1 disbursement per 2 months) + hardcoded mission: offgrid vertical grows India, battery, AWG, donated free to ISKON; Hindu temple dorms/pool/meditation/ayurveda rules in contract.`);
    console.log(`   – 100 LP monthly (expire EOM), 50 LP to propose, 1:1 vote, facility allowlist enforced, missionLog required.`);

    try {
        await wcProvider.disconnect();
    } catch (e) {}
    process.exit(0);
}

main().catch((error) => {
    console.error("\nDeployment failed:", error);
    process.exit(1);
});
