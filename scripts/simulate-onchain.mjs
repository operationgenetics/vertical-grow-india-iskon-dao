/**
 * Full on-chain lifecycle simulation on a local Anvil JSON-RPC chain.
 *
 * Exercises the production bytecode against real transactions: deploy -> key setup ->
 * bonding-curve unlock -> membership/proposal/vote -> hybrid WOTS+ECDSA disbursement ->
 * 60-day cooldown -> second disbursement -> delayed irreversible lock.
 *
 * Run with: npm run simulate
 */
import { spawn } from "child_process";
import { homedir } from "os";
import path from "path";
import { ethers } from "ethers";
import { generateWots, makeHybrid } from "../test/helpers/wots.mjs";

const RPC = "http://127.0.0.1:8545";
const CHAIN_ID = 31337;
const OBS = "0x57f77AeD5605Be539C055A56fB267D38d794Ec4A";
const SETUP_CONTROLLER = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";
const FUNDING_GOAL = ethers.parseUnits("5000000000", 18);
const GAS = { gasLimit: 2000000 }; // explicit limit: anvil estimation can under-estimate staticcall paths
const ARTIFACT = path.resolve("artifacts/contracts/VerticalGrowIndiaIskonDAO.sol/VerticalGrowIndiaIskonDAO.json");
const MOCK_ARTIFACT = path.resolve("artifacts/contracts/MockTokens.sol/MockOBSCombined.json");
const VAULT_ARTIFACT = path.resolve("artifacts/contracts/MockTokens.sol/MockERC20Vault.json");

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitForRpc(provider, tries = 100) {
  for (let i = 0; i < tries; i++) {
    try { await provider.getBlockNumber(); return; } catch { await sleep(100); }
  }
  throw new Error("Anvil RPC did not start");
}

async function send(txPromise, label) {
  try {
    const tx = await txPromise;
    const receipt = await tx.wait();
    if (receipt.status !== 1) throw new Error("transaction reverted");
    return receipt;
  } catch (e) {
    throw new Error(`${label}: ${e.shortMessage || e.message}`);
  }
}

function revertReason(hex) {
  try {
    const data = ethers.getBytes(hex);
    if (data.length >= 4 && ethers.hexlify(data.slice(0, 4)) === "0x08c379a0") {
      return ethers.AbiCoder.defaultAbiCoder().decode(["string"], ethers.hexlify(data.slice(4)))[0];
    }
  } catch {}
  return "";
}

async function expectRevert(txPromise, reason, provider) {
  let tx;
  try {
    tx = await txPromise;
  } catch (e) {
    if (String(e).includes(reason)) { console.log(`   ✓ reverted as expected: ${reason}`); return; }
    throw new Error(`Expected revert "${reason}" but got: ${e.shortMessage || e.message}`);
  }
  try {
    await tx.wait();
  } catch (e) {
    let detail = String(e.shortMessage || e.message || e);
    try {
      await provider.call({ to: tx.to, from: tx.from, data: tx.data, value: tx.value });
    } catch (callErr) {
      detail += " " + revertReason(callErr.data || callErr.info?.data || "");
    }
    if (detail.includes(reason)) { console.log(`   ✓ reverted as expected: ${reason}`); return; }
    throw new Error(`Expected revert "${reason}" but got: ${detail.slice(0, 200)}`);
  }
  throw new Error(`Expected revert "${reason}" but transaction succeeded`);
}

async function main() {
  const anvilPath = path.join(homedir(), ".foundry", "bin", "anvil");
  const anvil = spawn(anvilPath, ["--chain-id", String(CHAIN_ID), "--silent"], { stdio: ["ignore", "pipe", "pipe"] });
  let anvilLog = "";
  anvil.stdout.on("data", (d) => (anvilLog += d.toString()));
  anvil.stderr.on("data", (d) => (anvilLog += d.toString()));

  let dao;
  try {
    const provider = new ethers.JsonRpcProvider(RPC, undefined, { staticNetwork: true });
    await waitForRpc(provider);
    console.log("Anvil simulated chain is up. Chain ID:", (await provider.getNetwork()).chainId);

    const deployer = await provider.getSigner(0);
    // ethers Wallet signs locally and can reuse a stale nonce when anvil auto-mines quickly.
    const walletNonces = new Map();
    async function withNonce(wallet) {
      let n = walletNonces.get(wallet.address);
      if (n === undefined) n = await provider.getTransactionCount(wallet.address, "pending");
      walletNonces.set(wallet.address, n + 1);
      return { ...GAS, nonce: n };
    }
    const fs = await import("fs/promises");
    const artifact = JSON.parse(await fs.readFile(ARTIFACT, "utf8"));
    const mockArtifact = JSON.parse(await fs.readFile(MOCK_ARTIFACT, "utf8"));
    const vaultArtifact = JSON.parse(await fs.readFile(VAULT_ARTIFACT, "utf8"));

    // 1. Etch the OBS bonding-curve mock at the hardcoded production address on the simulated chain.
    const mockFactory = new ethers.ContractFactory(mockArtifact.abi, mockArtifact.bytecode, deployer);
    const mockTemplate = await mockFactory.deploy();
    await mockTemplate.waitForDeployment();
    await provider.send("anvil_setCode", [OBS, await provider.getCode(await mockTemplate.getAddress())]);
    const mockObs = new ethers.Contract(OBS, mockArtifact.abi, deployer);
    console.log("1. OBS mock etched at hardcoded address:", OBS);

    // 2. Deploy vault and DAO. The only privileged address is the hardcoded, non-rotatable setup controller.
    const vaultFactory = new ethers.ContractFactory(vaultArtifact.abi, vaultArtifact.bytecode, deployer);
    const vault = await vaultFactory.deploy();
    await vault.waitForDeployment();

    const robotKey = generateWots();
    const daoFactory = new ethers.ContractFactory(artifact.abi, artifact.bytecode, deployer);
    dao = await daoFactory.deploy(await vault.getAddress(), robotKey.pubkey, { gasLimit: 12000000 });
    await dao.waitForDeployment();
    const daoAddr = await dao.getAddress();
    const codeBytes = ((await provider.getCode(daoAddr)).length - 2) / 2;
    if (codeBytes > 24576) throw new Error(`Bytecode ${codeBytes} exceeds EIP-170 limit`);
    console.log("2. DAO deployed at:", daoAddr, "| runtime bytecode:", codeBytes, "bytes");

    await provider.send("anvil_impersonateAccount", [SETUP_CONTROLLER]);
    await provider.send("anvil_setBalance", [SETUP_CONTROLLER, ethers.toBeHex(ethers.parseEther("100"))]);
    const setupSigner = await provider.getSigner(SETUP_CONTROLLER);

    const robot = ethers.Wallet.createRandom().connect(provider);
    const recipient = ethers.Wallet.createRandom().connect(provider);
    await send(deployer.sendTransaction({ to: robot.address, value: ethers.parseEther("10") }), "fund robot");
    console.log("3. Hardcoded setup controller impersonated; robot ECDSA wallet:", robot.address);

    // 4. Configure robot WOTS key (only its hash is stored).
    await send(dao.connect(setupSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey, GAS), "setup robot");
    const storedHash = await dao.roomiePqcPubkeyHash();
    if (storedHash !== ethers.keccak256(robotKey.pubkey)) throw new Error("PQC key hash mismatch");
    console.log("4. Robot linked; stored WOTS key hash:", storedHash.slice(0, 18) + "...");

    // 5. Unlock at 5B DAI and fund the vault.
    await send(mockObs.setRaisedDAI(ethers.parseEther("1000"), GAS), "set low raised DAI");
    await send(dao.checkAndUnlockFunds(GAS), "check unlock (low)");
    if (await dao.fundsUnlocked()) throw new Error("Funds unlocked too early");
    await send(mockObs.setRaisedDAI(FUNDING_GOAL, GAS), "set 5B raised DAI");
    await send(dao.checkAndUnlockFunds(GAS), "check unlock (5B)");
    if (!(await dao.fundsUnlocked())) throw new Error("Funds did not unlock at 5B DAI");
    await send(vault.mint(daoAddr, ethers.parseEther("10000"), GAS), "fund vault");
    console.log("5. Bonding curve unlocked at 5B DAI; vault balance:", ethers.formatEther(await dao.getVaultBalance()), "OBS");

    // 6. Member -> proposal -> weighted vote.
    const proposer = ethers.Wallet.createRandom().connect(provider);
    await send(deployer.sendTransaction({ to: proposer.address, value: ethers.parseEther("2") }), "fund proposer");
    await send(dao.connect(proposer).joinDAO(await withNonce(proposer)), "join DAO (permissionless)");

    async function makeProposal(budget, description) {
      await send(dao.connect(proposer).createProposal(description, budget, 1, await withNonce(proposer)), "create proposal");
      const id = await dao.proposalCount();
      await send(dao.connect(proposer).vote(id, true, await withNonce(proposer)), "vote");
      await provider.send("anvil_increaseTime", [2 * 24 * 60 * 60]);
      await provider.send("anvil_mine", []);
      return id;
    }

    const p1 = await makeProposal(ethers.parseEther("100"), "OFFGRID VERTICAL GROW INDIA ISKON battery facility");
    console.log("6. Proposal", p1.toString(), "approved by weighted vote");

    const tag = "VERTICAL_GROW_INDIA_OFFGRID";
    const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery atmospheric water donated free";
    let currentKey = robotKey;
    async function disburse(proposalId, amount = ethers.parseEther("100")) {
      const nonce = await dao.robotExecutionNonce();
      const hash = ethers.solidityPackedKeccak256(
        ["address", "address", "uint256", "string", "uint256", "string", "uint256"],
        [robot.address, recipient.address, amount, tag, nonce, missionLog, proposalId]
      );
      const nextKey = generateWots();
      const payload = await makeHybrid(hash, currentKey, nextKey, robot);
      const tx = await dao.connect(robot)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](
        recipient.address, amount, tag, nonce, missionLog, payload, proposalId, await withNonce(robot)
      );
      return { tx, nextKey };
    }

    // 7. First real disbursement.
    const d1 = await disburse(p1);
    const r1 = await send(d1.tx, "disbursement #1");
    currentKey = d1.nextKey; // WOTS key rotated on-chain awaiting next disbursement
    if (await dao.disbursementCount() !== 1n) throw new Error("Disbursement count mismatch");
    if (await vault.balanceOf(recipient.address) !== ethers.parseEther("100")) throw new Error("Recipient balance mismatch");
    console.log("7. Disbursement #1 confirmed in block", r1.blockNumber, "| tx:", r1.hash.slice(0, 18) + "...");

    // 8. Immediate second disbursement must be blocked by the 60-day cooldown.
    await provider.send("anvil_increaseTime", [31 * 24 * 60 * 60]);
    await provider.send("anvil_mine", []);
    await send(dao.connect(proposer).claimMonthlyLP(await withNonce(proposer)), "claim next month LP");
    const p2 = await makeProposal(ethers.parseEther("100"), "OFFGRID BATTERY STORAGE ISKON atmospheric water");
    const dReject = await disburse(p2);
    await expectRevert(dReject.tx, "Robot timeout active", provider);

    // 9. After 61 days the second disbursement succeeds.
    await provider.send("anvil_increaseTime", [62 * 24 * 60 * 60]);
    await provider.send("anvil_mine", []);
    const d2 = await disburse(p2);
    await send(d2.tx, "disbursement #2");
    currentKey = d2.nextKey;
    console.log("9. Disbursement #2 confirmed after cooldown | count:", (await dao.disbursementCount()).toString());

    // 10. Delayed irreversible lock (re-configure to reset the 7-day window first).
    await send(dao.connect(setupSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey, GAS), "re-configure robot");
    await expectRevert(dao.connect(setupSigner).revokeRobotConfigUpdates(GAS), "Revoke delay active", provider);
    await provider.send("anvil_increaseTime", [8 * 24 * 60 * 60]);
    await provider.send("anvil_mine", []);
    await send(dao.connect(setupSigner).revokeRobotConfigUpdates(GAS), "final revoke");
    if (!(await dao.isFullyImmutable())) throw new Error("Contract not immutable after revoke");
    console.log("10. Contract fully immutable after 7-day revoke delay");

    // 11. Final state assertions.
    const summary = {
      dao: daoAddr,
      fundsUnlocked: await dao.fundsUnlocked(),
      robot: await dao.connectedRoomieRobotAddress(),
      robotExecutionNonce: (await dao.robotExecutionNonce()).toString(),
      disbursementCount: (await dao.disbursementCount()).toString(),
      totalDisbursedDAI: ethers.formatEther(await dao.totalFundsDisbursedDAI()),
      remainingVaultOBS: ethers.formatEther(await dao.getVaultBalance()),
      immutable: await dao.isFullyImmutable(),
      fundsUnlockedView: await dao.isFundsUnlockedView(),
      timeUntilNextDisbursement: (await dao.getTimeUntilNextDisbursement()).toString(),
    };
    console.log("\n=== SIMULATION SUMMARY ===");
    console.log(JSON.stringify(summary, null, 2));

    if (summary.fundsUnlockedView !== true || summary.immutable !== true || summary.disbursementCount !== "2") {
      throw new Error("Final state assertions failed");
    }
    console.log("\nALL ON-CHAIN SIMULATION CHECKS PASSED");
  } finally {
    anvil.kill("SIGTERM");
    if (anvilLog) console.error(anvilLog.slice(-1000));
  }
}

main().catch((e) => { console.error("Simulation failed:", e.shortMessage || e.message); process.exit(1); });
