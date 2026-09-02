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

    console.log("Connecting to WalletConnect relay network...");
    await wcProvider.connect();

    const wcBrowserProvider = new ethers.BrowserProvider(wcProvider, "any");
    const staticArbProvider = new ethers.JsonRpcProvider(ARBITRUM_RPC);

    const signer = await wcBrowserProvider.getSigner();
    const deployerAddress = await signer.getAddress();

    console.log(`\nSuccessfully Connected Wallet: ${deployerAddress}`);

    const factory = new ethers.ContractFactory(
        contractArtifact.abi,
        contractArtifact.bytecode,
        signer
    );

    // ── No manual entry needed: all hardcoded addresses are inside the contract ──
    // OBS token (vault + bonding curve) at 0x2D8760e2877148d239a54952A458710553B2B54b – hardcoded in contract
    // MASTER_CONTROLLER_WALLET at 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e – hardcoded in contract
    // Just ensure correct file path (artifacts/contracts/VerticalGrowIndiaIskonDAO.sol/VerticalGrowIndiaIskonDAO.json) and sign with MetaMask via WalletConnect.
    const vaultTokenArg = "0x2D8760e2877148d239a54952A458710553B2B54b"; // OBS token = vault + bonding curve
    const initialDaoPqcKey = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; // placeholder PQC key (32 bytes) – update later via setupRoomieRobotAndLock when Roomie MCU hardware arrives; biometric never on-chain, only pubkey

    console.log("Preparing deployment transaction with fixed constructor arguments...");
    console.log(`  OBS_TOKEN (vault+bonding curve): ${vaultTokenArg} (hardcoded)`);
    console.log(`  MASTER_CONTROLLER: 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e (hardcoded, can call setupRoomieRobotAndLock immediately after deploy)`);
    console.log(`  Initial DAO PQC placeholder: ${initialDaoPqcKey} (updatable until revokeRobotConfigUpdates)`);
    
    // Explicitly set gas parameters to prevent MetaMask estimation errors / high fee warnings
    const deployTx = await factory.getDeployTransaction(vaultTokenArg, initialDaoPqcKey, {
        gasLimit: 4500000,
        maxFeePerGas: ethers.parseUnits("0.1", "gwei"),
        maxPriorityFeePerGas: ethers.parseUnits("0.01", "gwei")
    });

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
    console.log(`4. DAO holds OBS vault; funds auto-unlock when OBS bonding curve hits 5B DAI (totalRaisedDAI). Robots enforce 60-day timeout (1 disbursement per 2 months) + hardcoded mission: offgrid vertical grows India, battery, AWG, donated free to ISKON.`);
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
