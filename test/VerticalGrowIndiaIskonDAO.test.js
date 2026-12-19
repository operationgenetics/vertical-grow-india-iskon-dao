import { expect } from "chai";
import pkg from "hardhat";
import { generateWots, signWots, verifyWots, makeHybrid, WOTS_PK_LEN, HYBRID_LEN } from "./helpers/wots.mjs";
const { ethers, network } = pkg;

describe("VerticalGrowIndiaIskonDAO - Production Test Suite (real hybrid WOTS + ECDSA)", function () {
  let dao, mockVault, mockOBS, owner, attacker, masterSigner, robot, robotKey, iskonRecipient;
  const EXPECTED_OBS_TOKEN = "0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8";
  const EXPECTED_VERIFIER = "0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92";
  const EXPECTED_MASTER_WALLET = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";
  const FUNDING_GOAL = 5_000_000_000n * 10n ** 18n;
  const ONE_HUNDRED = 100n * 10n ** 18n;
  const FIFTY = 50n * 10n ** 18n;

  async function impersonate(address) {
    await network.provider.send("hardhat_impersonateAccount", [address]);
    await network.provider.send("hardhat_setBalance", [address, "0x56BC75E2D63100000"]);
    return await ethers.getImpersonatedSigner(address);
  }

  async function etchMockOBSAtHardcoded() {
    const MockOBSFactory = await ethers.getContractFactory("MockOBSCombined");
    const mock = await MockOBSFactory.deploy();
    await mock.waitForDeployment();
    const code = await ethers.provider.getCode(await mock.getAddress());
    await network.provider.send("hardhat_setCode", [EXPECTED_OBS_TOKEN, code]);
    return new ethers.Contract(EXPECTED_OBS_TOKEN, MockOBSFactory.interface, owner);
  }

  async function createApprovedProposal(budget, description = "OFFGRID VERTICAL GROW INDIA ISKON solar facility") {
    const proposer = ethers.Wallet.createRandom().connect(ethers.provider);
    await owner.sendTransaction({ to: proposer.address, value: ethers.parseEther("2") });
    await dao.connect(masterSigner).approveMember(proposer.address);
    await dao.connect(proposer).joinDAO();
    await dao.connect(proposer).createProposal(description, budget, 1);
    const id = await dao.proposalCount();
    await dao.connect(proposer).vote(id, true);
    await network.provider.send("evm_increaseTime", [2 * 24 * 60 * 60]);
    await network.provider.send("evm_mine");
    return id;
  }

  async function disburse(recipientAddr, amount, facilityTag, missionLog, proposalId, overrides = {}) {
    const nonce = overrides.nonce ?? (await dao.robotExecutionNonce());
    const hash = ethers.solidityPackedKeccak256(
      ["address", "address", "uint256", "string", "uint256", "string", "uint256"],
      [robot.address, recipientAddr, amount, facilityTag, nonce, missionLog, proposalId]
    );
    const keypair = overrides.keypair ?? robotKey;
    const signer = overrides.signer ?? robot;
    const next = overrides.nextKeypair ?? generateWots();
    const payload = await makeHybrid(hash, keypair, next, signer);
    const tx = await dao.connect(overrides.caller ?? robot)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](
      recipientAddr, amount, facilityTag, nonce, missionLog, payload, proposalId
    );
    if (overrides.commit) { await tx.wait(); robotKey = next; } // WOTS key rotated on-chain
    return tx;
  }

  beforeEach(async function () {
    [owner, attacker] = await ethers.getSigners();
    const VaultFactory = await ethers.getContractFactory("MockERC20Vault");
    mockVault = await VaultFactory.deploy();
    await mockVault.waitForDeployment();

    robotKey = generateWots();
    const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
    dao = await DAOFactory.deploy(await mockVault.getAddress(), robotKey.pubkey, EXPECTED_MASTER_WALLET);
    await dao.waitForDeployment();

    masterSigner = await impersonate(EXPECTED_MASTER_WALLET);
    await dao.connect(masterSigner).approveMember(attacker.address);
    await dao.connect(masterSigner).approveMember(owner.address);

    robot = ethers.Wallet.createRandom().connect(ethers.provider);
    iskonRecipient = ethers.Wallet.createRandom().connect(ethers.provider);
    await owner.sendTransaction({ to: robot.address, value: ethers.parseEther("10") });
    await owner.sendTransaction({ to: await iskonRecipient.getAddress(), value: ethers.parseEther("1") });

    mockOBS = await etchMockOBSAtHardcoded();
  });

  // ── 1. Constants & configuration ────────────────────────────────────────────────────────
  describe("1. Hardcoded security & constants", function () {
    it("hardcodes OBS, verifier, master, funding goal, LP and cooldown", async function () {
      expect(await dao.OBS_TOKEN_ADDRESS()).to.equal(EXPECTED_OBS_TOKEN);
      expect(await dao.MASTER_CONTROLLER_WALLET()).to.equal(EXPECTED_MASTER_WALLET);
      expect(await dao.masterController()).to.equal(EXPECTED_MASTER_WALLET);
      expect(await dao.PQC_WOTS_VERIFIER()).to.equal(EXPECTED_VERIFIER);
      expect(await dao.CREATOR_WALLET()).to.equal(EXPECTED_MASTER_WALLET);
      expect(await dao.FUNDING_GOAL_DAI()).to.equal(FUNDING_GOAL);
      expect(await dao.MONTHLY_LP_GRANT()).to.equal(ONE_HUNDRED);
      expect(await dao.PROPOSAL_COST_LP()).to.equal(FIFTY);
      expect(await dao.SPENDING_COOLDOWN()).to.equal(60 * 24 * 60 * 60);
      expect(await dao.REVOKE_DELAY()).to.equal(7 * 24 * 60 * 60);
      expect(await dao.MASTER_TRANSFER_DELAY()).to.equal(2 * 24 * 60 * 60);
    });

    it("exposes mission, facility allowlist and 114 exact ingredients", async function () {
      expect(await dao.DORMS_PER_FACILITY()).to.equal(10000n);
      expect(await dao.MIN_AGE_YEARS()).to.equal(21n);
      expect(await dao.MIN_DAILY_MEDITATION_MINUTES()).to.equal(60n);
      expect(await dao.MEALS_PER_DAY()).to.equal(3n);
      const mission = await dao.DAO_MISSION();
      expect(mission).to.include("Hindu temples");
      expect(mission).to.include("Olympic pool");
      expect(mission).to.include("ayurveda");
      expect(await dao.ALLOWED_INGREDIENT_COUNT()).to.equal(114n);
      for (const ok of ["Jackfruit", "Turmeric", "Haridra", "Giloy", "Nannochloropsis oceanica", "Gambhari"]) {
        expect(await dao.isAllowedIngredient(ok), ok).to.equal(true);
      }
      for (const bad of ["Jack", "jackfruit", "Plastic", ""]) {
        expect(await dao.isAllowedIngredient(bad), bad).to.equal(false);
      }
      expect(await dao.isAllowedFacilityTag("HEATED_OLYMPIC_POOL")).to.equal(true);
      expect(await dao.isAllowedFacilityTag("RANDOM_FACILITY")).to.equal(false);
    });

    it("reports the real WOTS parameters", async function () {
      const [len, pkBytes, hybridBytes] = await dao.getWotsParams();
      expect(len).to.equal(67n);
      expect(pkBytes).to.equal(BigInt(WOTS_PK_LEN));
      expect(hybridBytes).to.equal(BigInt(HYBRID_LEN));
    });

    it("vault accepts OBS deposits and rejects ETH", async function () {
      expect(await dao.getVaultBalance()).to.equal(0);
      await (await mockVault.mint(await dao.getAddress(), ethers.parseEther("1000"))).wait();
      expect(await dao.getVaultBalance()).to.equal(ethers.parseEther("1000"));
      await (await mockVault.mint(attacker.address, ethers.parseEther("100"))).wait();
      await (await mockVault.connect(attacker).approve(await dao.getAddress(), ethers.parseEther("10"))).wait();
      await expect(dao.connect(attacker).depositVaultTokens(ethers.parseEther("10"))).to.emit(dao, "VaultDeposited");
      expect(await dao.getVaultBalance()).to.equal(ethers.parseEther("1010"));
      await expect(owner.sendTransaction({ to: await dao.getAddress(), value: ethers.parseEther("1") })).to.be.revertedWith("ETH not accepted: use OBS vault token");
    });

    it("sweeps forced ETH back to master", async function () {
      const daoAddr = await dao.getAddress();
      await network.provider.send("hardhat_setBalance", [daoAddr, "0xDE0B6B3A7640000"]); // 1 ETH
      await expect(dao.connect(masterSigner).sweepETH(attacker.address)).to.emit(dao, "EthSwept");
      expect(await ethers.provider.getBalance(daoAddr)).to.equal(0n);
      await expect(dao.connect(attacker).sweepETH(attacker.address)).to.be.revertedWith("Unauthorized: Master Controller only");
    });
  });

  // ── 2. Membership & voting ──────────────────────────────────────────────────────────────
  describe("2. Membership and weighted voting", function () {
    it("gates membership behind master approval", async function () {
      expect(await dao.membershipOpen()).to.equal(false);
      const stranger = ethers.Wallet.createRandom().connect(ethers.provider);
      await owner.sendTransaction({ to: stranger.address, value: ethers.parseEther("1") });
      await expect(dao.connect(stranger).joinDAO()).to.be.revertedWith("Membership not approved");
      await expect(dao.connect(stranger).approveMember(stranger.address)).to.be.revertedWith("Unauthorized: Master Controller only");
      await dao.connect(masterSigner).approveMember(stranger.address);
      await dao.connect(stranger).joinDAO();
      expect(await dao.getVotingPower(stranger.address)).to.equal(ONE_HUNDRED);
    });

    it("expires LP after 30 days and allows re-claim", async function () {
      await dao.connect(attacker).joinDAO();
      expect(await dao.getVotingPower(attacker.address)).to.equal(ONE_HUNDRED);
      await network.provider.send("evm_increaseTime", [31 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      expect(await dao.getVotingPower(attacker.address)).to.equal(0);
      await dao.connect(attacker).claimMonthlyLP();
      expect(await dao.getVotingPower(attacker.address)).to.equal(ONE_HUNDRED);
    });

    it("charges 50 LP per proposal and consumes remaining weight 1:1 on vote", async function () {
      await dao.connect(attacker).joinDAO();
      await dao.connect(attacker).createProposal("OFFGRID VERTICAL GROW INDIA ISKON solar facility", ethers.parseEther("100"), 7);
      expect(await dao.getVotingPower(attacker.address)).to.equal(FIFTY);
      expect((await dao.getProposal(1)).costPaidLP).to.equal(FIFTY);
      await dao.connect(owner).joinDAO();
      await dao.connect(owner).vote(1, true);
      expect(await dao.getVotingPower(owner.address)).to.equal(0);
      expect((await dao.getProposal(1)).forVotes).to.equal(ONE_HUNDRED);
      await expect(dao.connect(owner).vote(1, true)).to.be.revertedWith("Already voted on this proposal");
    });

    it("rejects a third proposal with insufficient LP and enforces mission alignment", async function () {
      await dao.connect(attacker).joinDAO();
      await dao.connect(attacker).createProposal("OFFGRID BATTERY STORAGE ISKON", ethers.parseEther("10"), 7);
      await dao.connect(attacker).createProposal("OFFGRID ATMOSPHERIC WATER ISKON", ethers.parseEther("10"), 7);
      expect(await dao.getVotingPower(attacker.address)).to.equal(0);
      await expect(dao.connect(attacker).createProposal("OFFGRID VERTICAL GROW", ethers.parseEther("10"), 7))
        .to.be.revertedWith("Insufficient active monthly LP tokens (50 LP required for proposal)");
      await dao.connect(owner).joinDAO();
      await expect(dao.connect(owner).createProposal("random unrelated proposal no keywords", ethers.parseEther("10"), 7))
        .to.be.revertedWith("Proposal must align with off-grid ISKON mission");
    });

    it("allows mission alignment via exact ingredient tokens only", async function () {
      await dao.connect(attacker).joinDAO();
      await dao.connect(attacker).createProposal("Grow Jackfruit Turmeric Shatavari harvest beds", ethers.parseEther("10"), 7);
      expect(await dao.getVotingPower(attacker.address)).to.equal(FIFTY);
    });
  });

  // ── 3. WOTS correctness ─────────────────────────────────────────────────────────────────
  describe("3. WOTS signature verification (on-chain)", function () {
    let harness;
    beforeEach(async function () {
      harness = await (await ethers.getContractFactory("WotsHarness")).deploy();
      await harness.waitForDeployment();
    });

    it("accepts a valid signature and rejects tampering", async function () {
      const msg = ethers.keccak256(ethers.toUtf8Bytes("production message"));
      const kp = generateWots();
      const sig = signWots(msg, kp.sk);
      expect(verifyWots(msg, sig, kp.pubkey)).to.equal(true);
      expect(await harness.verify(msg, sig, kp.pubkey)).to.equal(true);
      const otherMsg = ethers.keccak256(ethers.toUtf8Bytes("different message"));
      expect(await harness.verify(otherMsg, sig, kp.pubkey)).to.equal(false);
      expect(await harness.verify(msg, sig, generateWots().pubkey)).to.equal(false);
      const tamperedBytes = ethers.getBytes(sig);
      tamperedBytes[100] ^= 0x01;
      expect(await harness.verify(msg, ethers.hexlify(tamperedBytes), kp.pubkey)).to.equal(false);
    });

    it("rejects wrong lengths and zero hash", async function () {
      const msg = ethers.keccak256(ethers.toUtf8Bytes("x"));
      const kp = generateWots();
      expect(await harness.verify(msg, "0x1234", kp.pubkey)).to.equal(false);
      expect(await harness.verify(ethers.ZeroHash, signWots(msg, kp.sk), kp.pubkey)).to.equal(false);
      expect(await harness.verify(msg, signWots(msg, kp.sk), "0x1234")).to.equal(false);
    });
  });

  // ── 4. Bonding curve ────────────────────────────────────────────────────────────────────
  describe("4. Bonding curve unlock", function () {
    it("stays locked below 5B and unlocks at 5B", async function () {
      expect(await dao.fundsUnlocked()).to.equal(false);
      await (await mockOBS.setRaisedDAI(ethers.parseEther("1000"))).wait();
      expect(await dao.getBondingCurveRaisedDAI()).to.equal(ethers.parseEther("1000"));
      await (await dao.checkAndUnlockFunds()).wait();
      expect(await dao.fundsUnlocked()).to.equal(false);
      await (await mockOBS.setRaisedDAI(FUNDING_GOAL)).wait();
      await (await dao.checkAndUnlockFunds()).wait();
      expect(await dao.fundsUnlocked()).to.equal(true);
      expect(await dao.isFundsUnlockedView()).to.equal(true);
    });

    it("handles an OBS address with no code gracefully", async function () {
      await network.provider.send("hardhat_setCode", [EXPECTED_OBS_TOKEN, "0x"]);
      const VaultFactory = await ethers.getContractFactory("MockERC20Vault");
      const v2 = await VaultFactory.deploy(); await v2.waitForDeployment();
      const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
      const dao2 = await DAOFactory.deploy(await v2.getAddress(), robotKey.pubkey, EXPECTED_MASTER_WALLET);
      await dao2.waitForDeployment();
      expect(await dao2.isFundsUnlockedView()).to.equal(false);
      await (await dao2.checkAndUnlockFunds()).wait();
      expect(await dao2.fundsUnlocked()).to.equal(false);
      await etchMockOBSAtHardcoded();
    });
  });

  // ── 5. Key management ───────────────────────────────────────────────────────────────────
  describe("5. Robot/PQC setup, master rotation, immutability", function () {
    it("rejects unauthorized setup, key update, revoke and pause", async function () {
      await expect(dao.connect(attacker).setupRoomieRobotAndLock(robot.address, robotKey.pubkey)).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(dao.connect(attacker).updateDaoPqcPublicKey(robotKey.pubkey)).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(dao.connect(attacker).revokeRobotConfigUpdates()).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(dao.connect(attacker).setDisbursementsPaused(true)).to.be.revertedWith("Unauthorized: Master Controller only");
    });

    it("stores only the WOTS public-key hash and allows updates", async function () {
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey);
      expect(await dao.connectedRoomieRobotAddress()).to.equal(robot.address);
      expect(await dao.roomiePqcPubkeyHash()).to.equal(ethers.keccak256(robotKey.pubkey));
      expect(await dao.systemPermanentlyLocked()).to.equal(true);
      const kp2 = generateWots();
      const robot2 = ethers.Wallet.createRandom().address;
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robot2, kp2.pubkey);
      expect(await dao.connectedRoomieRobotAddress()).to.equal(robot2);
      expect(await dao.roomiePqcPubkeyHash()).to.equal(ethers.keccak256(kp2.pubkey));
      await dao.connect(masterSigner).updateDaoPqcPublicKey(kp2.pubkey);
      expect(await dao.daoPqcPubkeyHash()).to.equal(ethers.keccak256(kp2.pubkey));
      await expect(dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, "0x1234")).to.be.revertedWith("WOTS public key must be 2144 bytes");
    });

    it("enforces the 7-day revoke delay and then becomes immutable", async function () {
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey);
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates()).to.be.revertedWith("Revoke delay active: 7 days after last config change");
      await network.provider.send("evm_increaseTime", [8 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates()).to.emit(dao, "RobotConfigUpdatesRevoked");
      expect(await dao.isFullyImmutable()).to.equal(true);
      await expect(dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey)).to.be.revertedWith("Robot configuration updates permanently locked");
      await expect(dao.connect(masterSigner).updateDaoPqcPublicKey(robotKey.pubkey)).to.be.revertedWith("Configuration permanently locked");
      await expect(dao.connect(masterSigner).setDisbursementsPaused(true)).to.be.revertedWith("Configuration permanently locked");
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates()).to.be.revertedWith("Already revoked");
    });

    it("refuses to revoke without a configured robot", async function () {
      await network.provider.send("evm_increaseTime", [8 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates()).to.be.revertedWith("Robot not configured before revoke");
    });

    it("rotates master control in two delayed steps", async function () {
      await expect(dao.connect(attacker).queueMasterTransfer(attacker.address)).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(dao.connect(attacker).acceptMasterControl()).to.be.revertedWith("No pending transfer");
      await dao.connect(masterSigner).queueMasterTransfer(owner.address);
      expect(await dao.pendingMaster()).to.equal(owner.address);
      await expect(dao.connect(owner).acceptMasterControl()).to.be.revertedWith("Master transfer delay active");
      await network.provider.send("evm_increaseTime", [3 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await expect(dao.connect(owner).acceptMasterControl()).to.emit(dao, "MasterControlTransferred");
      expect(await dao.masterController()).to.equal(owner.address);
      expect(await dao.pendingMaster()).to.equal(ethers.ZeroAddress);
      await expect(dao.connect(masterSigner).approveMember(attacker.address)).to.be.revertedWith("Unauthorized: Master Controller only");
    });
  });

  // ── 6. Disbursements ────────────────────────────────────────────────────────────────────
  describe("6. Robot disbursement with real hybrid signature", function () {
    async function prepareUnlockedAndRobot() {
      await mockOBS.setRaisedDAI(FUNDING_GOAL);
      await (await dao.checkAndUnlockFunds()).wait();
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey);
      await (await mockVault.mint(await dao.getAddress(), ethers.parseEther("10000"))).wait();
    }

    it("requires bonding unlock and system lock", async function () {
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robot.address, robotKey.pubkey);
      await (await mockVault.mint(await dao.getAddress(), ethers.parseEther("100"))).wait();
      const id = await createApprovedProposal(ethers.parseEther("100"));
      await expect(disburse(await iskonRecipient.getAddress(), ethers.parseEther("10"), "VERTICAL_GROW_INDIA_OFFGRID", "OFFGRID VERTICAL GROW ISKON free battery", id))
        .to.be.revertedWith("Treasury vault funds not unlocked via 5B DAI bonding curve");
      await mockOBS.setRaisedDAI(FUNDING_GOAL);
      await dao.checkAndUnlockFunds();
      const dao2Factory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
      const dao2 = await dao2Factory.deploy(await mockVault.getAddress(), robotKey.pubkey, EXPECTED_MASTER_WALLET);
      await dao2.waitForDeployment();
      expect(await dao2.fundsUnlocked()).to.equal(false);
    });

    it("honors the emergency pause", async function () {
      await prepareUnlockedAndRobot();
      await dao.connect(masterSigner).setDisbursementsPaused(true);
      const id = await createApprovedProposal(ethers.parseEther("100"));
      await expect(disburse(await iskonRecipient.getAddress(), ethers.parseEther("10"), "VERTICAL_GROW_INDIA_OFFGRID", "OFFGRID VERTICAL GROW ISKON free battery", id))
        .to.be.revertedWith("Disbursements paused");
      await dao.connect(masterSigner).setDisbursementsPaused(false);
      await expect(disburse(await iskonRecipient.getAddress(), ethers.parseEther("10"), "VERTICAL_GROW_INDIA_OFFGRID", "OFFGRID VERTICAL GROW ISKON free battery", id))
        .to.emit(dao, "FundsDisbursedByRobot");
    });

    it("disburses with valid hybrid sig and enforces the 60-day cooldown", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("100");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery and atmospheric water donated free";
      const p1 = await createApprovedProposal(amount);
      const next1 = generateWots();
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, p1, { commit: true, nextKeypair: next1 })).to.emit(dao, "FundsDisbursedByRobot");
      // One-time-key guarantee: the stored commitment rotated to the newly published key.
      expect(await dao.roomiePqcPubkeyHash()).to.equal(ethers.keccak256(next1.pubkey));
      expect(await dao.disbursementCount()).to.equal(1);
      const log = await dao.getDisbursement(1);
      expect(log.fullyOffGridSolarPowered).to.equal(true);
      expect(log.amountDAI).to.equal(amount);
      expect(await ethers.provider.getBalance(await dao.getAddress())).to.equal(0n);

      const p2 = await createApprovedProposal(amount);
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, p2)).to.be.revertedWith("Robot timeout active: Funds can only be released 1 time every 2 months");
      await network.provider.send("evm_increaseTime", [61 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, p2, { commit: true })).to.emit(dao, "FundsDisbursedByRobot");
      expect(await dao.disbursementCount()).to.equal(2);
    });

    it("enforces facility allowlist and mission log", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const id = await createApprovedProposal(ethers.parseEther("100"));
      await expect(disburse(recipientAddr, ethers.parseEther("10"), "RANDOM_FACILITY", "OFFGRID VERTICAL GROW ISKON battery", id))
        .to.be.revertedWith("Facility not in hardcoded off-grid ISKON allowlist");
      await expect(disburse(recipientAddr, ethers.parseEther("10"), "BATTERY_STORAGE_OFFGRID", "random log without any keywords", id))
        .to.be.revertedWith("MissionLog must reference hardcoded mission (offgrid/ISKON/vertical/battery/AWG)");
      await expect(disburse(recipientAddr, ethers.parseEther("10"), "VERTICAL_GROW_BUFFET", "Grow Spirulina Nannochloropsis oceanica Ashwagandha Tulsi", id))
        .to.emit(dao, "FundsDisbursedByRobot");
    });

    it("rejects unlinked, unapproved, oversized and reused proposals", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("10");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery donated free";
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, 0)).to.be.revertedWith("Disbursement must link to approved proposal");
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, 999)).to.be.revertedWith("Invalid linked proposal");
      await expect(disburse(recipientAddr, ethers.parseEther("1000"), facilityTag, missionLog, await createApprovedProposal(ethers.parseEther("100"))))
        .to.be.revertedWith("Amount exceeds proposal budget");
      const id = await createApprovedProposal(ethers.parseEther("100"));
      await disburse(recipientAddr, amount, facilityTag, missionLog, id);
      await network.provider.send("evm_increaseTime", [61 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, id)).to.be.revertedWith("Proposal already executed/disbursed");
    });

    it("rejects a wrong WOTS key, wrong ECDSA signer, wrong nonce and short payload", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("10");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery donated free";
      const id = await createApprovedProposal(ethers.parseEther("100"));
      const wrongKey = generateWots();

      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, id, { keypair: wrongKey }))
        .to.be.revertedWith("Robot PQC Failure: hybrid WOTS+ECDSA invalid, nonce mismatch, or wrong key");

      const nonce = await dao.robotExecutionNonce();
      const hash = ethers.solidityPackedKeccak256(
        ["address", "address", "uint256", "string", "uint256", "string", "uint256"],
        [robot.address, recipientAddr, amount, facilityTag, nonce, missionLog, id]
      );
      const next = generateWots();
      const digest = ethers.keccak256(ethers.solidityPacked(["bytes32", "bytes32"], [hash, ethers.keccak256(next.pubkey)]));
      const badSignerPayload = ethers.concat([signWots(digest, robotKey.sk), robotKey.pubkey, next.pubkey, await attacker.signMessage(ethers.getBytes(digest))]);
      await expect(dao.connect(robot)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, badSignerPayload, id))
        .to.be.revertedWith("Robot PQC Failure: hybrid WOTS+ECDSA invalid, nonce mismatch, or wrong key");

      await expect(disburse(recipientAddr, amount, facilityTag, missionLog, id, { nonce: 999 })).to.be.revertedWith("Invalid execution nonce");
      await expect(dao.connect(robot)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, "0x1234", id))
        .to.be.revertedWith("Robot PQC Failure: hybrid WOTS+ECDSA invalid, nonce mismatch, or wrong key");
    });
  });

  // ── 7. DAO attestation with master hybrid key ──────────────────────────────────────────
  describe("7. DAO PQC attestation", function () {
    it("accepts master WOTS+ECDSA and increments nonce", async function () {
      const VaultFactory = await ethers.getContractFactory("MockERC20Vault");
      const v = await VaultFactory.deploy(); await v.waitForDeployment();
      const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
      const kp = generateWots();
      const d2 = await DAOFactory.deploy(await v.getAddress(), kp.pubkey, owner.address);
      await d2.waitForDeployment();
      const data = ethers.toUtf8Bytes("offgrid ISKON action");
      const nonce = await d2.daoGovernanceNonce();
      const hash = ethers.keccak256(ethers.solidityPacked(["bytes", "uint256"], [data, nonce]));
      const nextKp = generateWots();
      const payload = await makeHybrid(hash, kp, nextKp, owner);
      await expect(d2.executePqcSecuredDaoAction(data, nonce, payload)).to.emit(d2, "DAOActionExecutedWithPQC");
      expect(await d2.daoPqcPubkeyHash()).to.equal(ethers.keccak256(nextKp.pubkey));
      expect(await d2.daoGovernanceNonce()).to.equal(1n);
      await expect(d2.executePqcSecuredDaoAction(data, nonce, payload)).to.be.revertedWith("Invalid DAO nonce");
    });

    it("rejects a non-master ECDSA signer", async function () {
      const data = ethers.toUtf8Bytes("action");
      const nonce = await dao.daoGovernanceNonce();
      const hash = ethers.keccak256(ethers.solidityPacked(["bytes", "uint256"], [data, nonce]));
      const next = generateWots();
      const digest = ethers.keccak256(ethers.solidityPacked(["bytes32", "bytes32"], [hash, ethers.keccak256(next.pubkey)]));
      const payload = ethers.concat([signWots(digest, robotKey.sk), robotKey.pubkey, next.pubkey, await attacker.signMessage(ethers.getBytes(digest))]);
      await expect(dao.executePqcSecuredDaoAction(data, nonce, payload))
        .to.be.revertedWith("DAO PQC Failure: hybrid WOTS+ECDSA invalid or signer not master");
    });
  });

  // ── 8. Deploy script contract ───────────────────────────────────────────────────────────
  describe("8. Deploy script", function () {
    it("uses WalletConnect on Arbitrum One with no private key", async function () {
      const fs = await import("fs");
      const content = fs.readFileSync("deploy.cjs", "utf8");
      for (const s of ["WalletConnect", EXPECTED_OBS_TOKEN, EXPECTED_VERIFIER, "42161", "arb1.arbitrum.io", "setupRoomieRobotAndLock", "DAO_WOTS_PUBKEY", "verifyDeployment"]) {
        expect(content, s).to.include(s);
      }
      expect(content).to.not.include("PRIVATE_KEY");
    });
  });
});
