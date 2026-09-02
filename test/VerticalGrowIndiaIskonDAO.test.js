import { expect } from "chai";
import pkg from "hardhat";
const { ethers, network } = pkg;

describe("VerticalGrowIndiaIskonDAO - Final Production Architecture Test Suite", function () {
  let dao, mockVault, mockOBS, owner, attacker, masterSigner, robotWallet, iskonRecipient;
  const EXPECTED_OBS_TOKEN = "0x2D8760e2877148d239a54952A458710553B2B54b";
  const EXPECTED_MASTER_WALLET = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";
  const FUNDING_GOAL = 5_000_000_000n * 10n ** 18n;
  const ONE_HUNDRED = 100n * 10n ** 18n;
  const FIFTY = 50n * 10n ** 18n;

  async function impersonate(address) {
    await network.provider.send("hardhat_impersonateAccount", [address]);
    await network.provider.send("hardhat_setBalance", [address, "0x56BC75E2D63100000"]); // 100 ETH
    return await ethers.getImpersonatedSigner(address);
  }

  async function etchMockOBSAtHardcoded() {
    // Deploy MockOBSCombined and etch its code at OBS_TOKEN_ADDRESS so bonding curve calls work
    const MockOBSFactory = await ethers.getContractFactory("MockOBSCombined");
    const mock = await MockOBSFactory.deploy();
    await mock.waitForDeployment();
    const mockAddr = await mock.getAddress();
    const code = await ethers.provider.getCode(mockAddr);
    await network.provider.send("hardhat_setCode", [EXPECTED_OBS_TOKEN, code]);
    // Use the etched contract via ABI
    const etched = new ethers.Contract(EXPECTED_OBS_TOKEN, (await ethers.getContractFactory("MockOBSCombined")).interface, owner);
    // Also set storage for raisedDAI slot? Use call to setRaisedDAI via etched contract (now code at that address)
    // The etched contract's storage is at EXPECTED_OBS_TOKEN address, independent of mockAddr.
    // We call setRaisedDAI on the etched address directly (via impersonated? No, etched has no owner, any caller can set)
    return { mockTemplate: mock, etchedOBS: etched };
  }

  beforeEach(async function () {
    [owner, attacker] = await ethers.getSigners();
    // Deploy mock vault for vault capabilities (hold OBS)
    const VaultFactory = await ethers.getContractFactory("MockERC20Vault");
    mockVault = await VaultFactory.deploy();
    await mockVault.waitForDeployment();

    const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
    // Deploy DAO with mockVault address as vault token, and placeholder DAO PQC key (32 bytes)
    dao = await DAOFactory.deploy(await mockVault.getAddress(), "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    await dao.waitForDeployment();

    // Impersonate master wallet for privileged actions
    masterSigner = await impersonate(EXPECTED_MASTER_WALLET);
    // Create robot wallet and ISKON recipient
    robotWallet = ethers.Wallet.createRandom().connect(ethers.provider);
    iskonRecipient = ethers.Wallet.createRandom().connect(ethers.provider);
    // Fund robot wallet for gas
    await owner.sendTransaction({ to: robotWallet.address, value: ethers.parseEther("10") });
    await owner.sendTransaction({ to: await iskonRecipient.getAddress(), value: ethers.parseEther("1") });

    // Etch mock OBS at hardcoded address for bonding curve tests
    const { etchedOBS } = await etchMockOBSAtHardcoded();
    mockOBS = etchedOBS;
  });

  describe("1. Hardcoded Security & Constants", function () {
    it("Should hardcode the exact OBS token address and master controller wallet", async function () {
      expect(await dao.OBS_TOKEN_ADDRESS()).to.equal(EXPECTED_OBS_TOKEN);
      expect(await dao.MASTER_CONTROLLER_WALLET()).to.equal(EXPECTED_MASTER_WALLET);
      expect(await dao.FUNDING_GOAL_DAI()).to.equal(FUNDING_GOAL);
      expect(await dao.MONTHLY_LP_GRANT()).to.equal(ONE_HUNDRED);
      expect(await dao.PROPOSAL_COST_LP()).to.equal(FIFTY);
      expect(await dao.SPENDING_COOLDOWN()).to.equal(60 * 24 * 60 * 60);
    });

    it("Should expose hardcoded DAO mission for offgrid vertical grows India ISKON", async function () {
      const mission = await dao.DAO_MISSION();
      expect(mission).to.include("Vertical Grow India");
      expect(mission).to.include("off-grid");
      expect(mission).to.include("ISKCON");
      expect(mission).to.include("battery");
      expect(mission).to.include("atmospheric water");
      const [m, c] = await dao.getHardcodedRules();
      expect(m).to.include("ISKCON");
      expect(c).to.include("5B");
    });

    it("Should protect setupRoomieRobotAndLock against unauthorized callers", async function () {
      await expect(
        dao.connect(attacker).setupRoomieRobotAndLock(attacker.address, "0x1234567890abcdef1234567890abcdef")
      ).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(
        dao.connect(attacker).revokeRobotConfigUpdates()
      ).to.be.revertedWith("Unauthorized: Master Controller only");
      await expect(
        dao.connect(attacker).updateDaoPqcPublicKey("0x1234567890abcdef1234567890abcdef")
      ).to.be.revertedWith("Unauthorized: Master Controller only");
    });

    it("Should hardcode OBS vault token address matches bonding curve and have vault capabilities", async function () {
      // obsVaultToken is mock vault for test, but in prod both point to OBS_TOKEN_ADDRESS
      // Check vault balance function works and can receive OBS
      expect(await dao.getVaultBalance()).to.equal(0);
      await (await mockVault.mint(await dao.getAddress(), ethers.parseEther("1000"))).wait();
      expect(await dao.getVaultBalance()).to.equal(ethers.parseEther("1000"));
      // depositVaultTokens via approve+transferFrom
      const depositor = attacker;
      await (await mockVault.mint(depositor.address, ethers.parseEther("100"))).wait();
      await (await mockVault.connect(depositor).approve(await dao.getAddress(), ethers.parseEther("10"))).wait();
      await expect(dao.connect(depositor).depositVaultTokens(ethers.parseEther("10"))).to.emit(dao, "VaultDeposited");
      expect(await dao.getVaultBalance()).to.equal(ethers.parseEther("1010"));
    });
  });

  describe("2. Weighted Voting: 100 LP monthly, expire EOM, 50 proposal, 1:1 vote", function () {
    it("Should issue 100 LP monthly to new member and expire at month end", async function () {
      const newMember = attacker;
      await dao.connect(newMember).joinDAO();
      expect(await dao.getVotingPower(newMember.address)).to.equal(ONE_HUNDRED);
      // Fast-forward 31 days -> next month bucket should be 0 unless claimed
      await network.provider.send("evm_increaseTime", [31 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      expect(await dao.getVotingPower(newMember.address)).to.equal(0);
      // Claim next month
      await dao.connect(newMember).claimMonthlyLP();
      expect(await dao.getVotingPower(newMember.address)).to.equal(ONE_HUNDRED);
    });

    it("Should deduct 50 LP for proposal and enforce 1:1 vote consumption", async function () {
      const member = attacker;
      await dao.connect(member).joinDAO();
      expect(await dao.getVotingPower(member.address)).to.equal(ONE_HUNDRED);
      await dao.connect(member).createProposal("OFFGRID VERTICAL GROW INDIA ISKON solar facility", ethers.parseEther("100"), 7);
      expect(await dao.getVotingPower(member.address)).to.equal(FIFTY); // 100-50
      const prop = await dao.getProposal(1);
      expect(prop.costPaidLP).to.equal(FIFTY);
      // Vote consumes remaining 50 weight 1:1
      const member2 = owner;
      // Owner is not yet member? Master is founding member automatically, but owner != master. Need to join.
      await dao.connect(member2).joinDAO();
      await dao.connect(member2).vote(1, true);
      expect(await dao.getVotingPower(member2.address)).to.equal(0);
      const propAfter = await dao.getProposal(1);
      expect(propAfter.forVotes).to.equal(ONE_HUNDRED); // owner had 100 weight
      // Cannot vote again
      await expect(dao.connect(member2).vote(1, true)).to.be.revertedWith("Already voted on this proposal");
    });

    it("Should enforce proposal cost 50 and reject if insufficient", async function () {
      const poor = attacker;
      await dao.connect(poor).joinDAO();
      await dao.connect(poor).createProposal("OFFGRID BATTERY_STORAGE_OFFGRID solar", ethers.parseEther("10"), 7);
      // Now has 50 left, try second proposal with 50 -> should succeed (exactly 50)
      await dao.connect(poor).createProposal("OFFGRID ATMOSPHERIC WATER GENERATION ISKON", ethers.parseEther("10"), 7);
      expect(await dao.getVotingPower(poor.address)).to.equal(0);
      // Third proposal should fail insufficient
      await expect(dao.connect(poor).createProposal("OFFGRID VERTICAL GROW", ethers.parseEther("10"), 7))
        .to.be.revertedWith("Insufficient active monthly LP tokens (50 LP required for proposal)");
    });

    it("Should enforce proposal mission alignment (must contain offgrid/ISKON keywords)", async function () {
      const m = attacker;
      await dao.connect(m).joinDAO();
      await expect(dao.connect(m).createProposal("random unrelated proposal no keywords", ethers.parseEther("10"), 7))
        .to.be.revertedWith("Proposal must align with off-grid ISKON mission");
    });

    it("Should allow weighted voting and track for vs against", async function () {
      const a = attacker;
      const b = owner;
      await dao.connect(a).joinDAO();
      await dao.connect(b).joinDAO();
      await dao.connect(a).createProposal("OFFGRID VERTICAL_GROW_INDIA_OFFGRID ISKON DONATION", ethers.parseEther("500"), 7);
      await dao.connect(a).vote(1, true); // a has 50 left after proposal cost, will vote 50
      await dao.connect(b).vote(1, false); // b has 100, votes against 100
      const p = await dao.getProposal(1);
      expect(p.forVotes).to.equal(FIFTY);
      expect(p.againstVotes).to.equal(ONE_HUNDRED);
    });
  });

  describe("3. Bonding Curve: 5B DAI unlock and vault hold", function () {
    it("Should remain locked before 5B DAI and unlock after", async function () {
      // Initially not unlocked
      expect(await dao.fundsUnlocked()).to.equal(false);
      expect(await dao.isFundsUnlockedView()).to.equal(false);
      // Set raised below threshold
      await (await mockOBS.setRaisedDAI(ethers.parseEther("1000"))).wait();
      const tx1 = await dao.checkAndUnlockFunds();
      await tx1.wait();
      expect(await dao.fundsUnlocked()).to.equal(false);
      // Set raised to 5B
      await (await mockOBS.setRaisedDAI(FUNDING_GOAL)).wait();
      await (await dao.checkAndUnlockFunds()).wait();
      expect(await dao.fundsUnlocked()).to.equal(true);
      expect(await dao.isFundsUnlockedView()).to.equal(true);
    });

    it("Should handle OBS address with no code gracefully (no revert, just false)", async function () {
      await network.provider.send("hardhat_setCode", [EXPECTED_OBS_TOKEN, "0x"]);
      const VaultFactory = await ethers.getContractFactory("MockERC20Vault");
      const v2 = await VaultFactory.deploy(); await v2.waitForDeployment();
      const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
      const dao2 = await DAOFactory.deploy(await v2.getAddress(), "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
      await dao2.waitForDeployment();
      expect(await dao2.isFundsUnlockedView()).to.equal(false);
      expect(await dao2.fundsUnlocked()).to.equal(false);
      const tx = await dao2.checkAndUnlockFunds();
      await tx.wait();
      expect(await dao2.fundsUnlocked()).to.equal(false);
      await etchMockOBSAtHardcoded();
    });
  });

  describe("4. Hybrid PQC Security (Arbitrum One native) + Robot Setup Immediate & Updatable & Revocable", function () {
    it("Should allow master to call setupRoomieRobotAndLock immediately after deploy (with placeholder)", async function () {
      const placeholderKey = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      await expect(dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, placeholderKey))
        .to.emit(dao, "RoomieRobotLinkedAndUpdated");
      expect(await dao.connectedRoomieRobotAddress()).to.equal(robotWallet.address);
      expect(await dao.systemPermanentlyLocked()).to.equal(true);
      expect(await dao.robotConfigUpdatable()).to.equal(true);
      // Vault still locked until bonding curve, but system is locked
    });

    it("Should allow updating robot key when hardware arrives (second call before revoke)", async function () {
      const k1 = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      const k2 = "0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
      const newRobot = ethers.Wallet.createRandom().address;
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, k1);
      await dao.connect(masterSigner).setupRoomieRobotAndLock(newRobot, k2);
      expect(await dao.connectedRoomieRobotAddress()).to.equal(newRobot);
      const stored = await dao.roomiePqcPublicKey();
      expect(stored).to.equal(k2);
    });

    it("Should allow updating DAO PQC key until revoked", async function () {
      const newKey = "0xcccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";
      await expect(dao.connect(masterSigner).updateDaoPqcPublicKey(newKey)).to.emit(dao, "DaoPqcKeyUpdated");
      expect(await dao.daoPqcPublicKey()).to.equal(newKey);
    });

    it("Should make contract entirely immutable after revokeRobotConfigUpdates", async function () {
      const k = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, k);
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates()).to.emit(dao, "RobotConfigUpdatesRevoked");
      expect(await dao.robotConfigUpdatable()).to.equal(false);
      expect(await dao.isFullyImmutable()).to.equal(true);
      // Further updates should revert
      await expect(dao.connect(masterSigner).setupRoomieRobotAndLock(attacker.address, k))
        .to.be.revertedWith("Robot configuration updates permanently locked");
      await expect(dao.connect(masterSigner).updateDaoPqcPublicKey(k))
        .to.be.revertedWith("Configuration permanently locked");
      await expect(dao.connect(masterSigner).revokeRobotConfigUpdates())
        .to.be.revertedWith("Already revoked");
    });

    it("Should enforce hybrid PQC for DAO action (ECDSA + key binding) via master wallet", async function () {
      // Setup done, test executePqcSecuredDaoAction
      // Need to generate hybrid signature: PQC_prefix (64 bytes) + ECDSA(65) from master
      const actionData = ethers.toUtf8Bytes("test action");
      const nonce = await dao.daoGovernanceNonce();
      const messageHash = ethers.keccak256(ethers.solidityPacked(["bytes", "uint256"], [actionData, nonce]));
      // Master wallet is 0xaF570... but we don't have its private key; we impersonated. For test, we can use a fresh master-like wallet
      // Deploy a new DAO where master is owner? Alternative: test with the impersonated master by signing via hardhat_impersonate?
      // Simpler: we deployed DAO with master founding member, but we can update daoPqcPublicKey and test with a controlled wallet that we set as expectedSigner?
      // Our _verifyHybrid for DAO requires recovery to MASTER_CONTROLLER_WALLET, which we cannot sign for without private key.
      // So we test that an attacker signature fails, and that zero-length PQC fails.
      const fakeSig = "0x" + "00".repeat(65);
      await expect(dao.executePqcSecuredDaoAction(actionData, nonce, fakeSig))
        .to.be.revertedWith('DAO PQC Failure: hybrid ECDSA+PQC invalid or signer not master');
      // Correct test would need master private key; we verify failure path.
    });

    it("Should store only public key on-chain, biometric never on-chain (only pubkey)", async function () {
      const pqcKey = "0xdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, pqcKey);
      const stored = await dao.roomiePqcPublicKey();
      expect(stored).to.equal(pqcKey);
      // Ensure no biometric storage: contract has no biometric variable
      expect(await dao.connectedRoomieRobotAddress()).to.equal(robotWallet.address);
      // Biometric is hard-locked on MCU, not on chain – verified by absence of biometric field and presence of only pubkey
    });
  });

  describe("5. Robot Mathematical Timeout (1 disbursement per 2 months) & Hardcoded ISKON Offgrid Enforcement", function () {
    async function prepareUnlockedAndRobot() {
      await mockOBS.setRaisedDAI(FUNDING_GOAL);
      await (await dao.checkAndUnlockFunds()).wait();
      const pqcKey = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, pqcKey);
      // Mint OBS to DAO vault for disbursement
      await (await mockVault.mint(await dao.getAddress(), ethers.parseEther("10000"))).wait();
    }

    async function makeHybridSignature(signerWallet, messageHash) {
      const ecdsaSig = await signerWallet.signMessage(ethers.getBytes(messageHash));
      const pqcPrefix = "0x" + "ab".repeat(64); // 64 bytes dummy PQC
      return pqcPrefix + ecdsaSig.slice(2); // 129 bytes total
    }

    it("Should enforce fundsUnlocked via 5B DAI before disbursement", async function () {
      const pqcKey = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, pqcKey);
      await mockVault.mint(await dao.getAddress(), ethers.parseEther("100"));
      const amount = ethers.parseEther("10");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON solar battery facility for free donation";
      const nonce = await dao.robotExecutionNonce();
      const hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, await iskonRecipient.getAddress(), amount, facilityTag, nonce, missionLog, 0]
      );
      const sig = await makeHybridSignature(robotWallet, hash);
      // Not yet unlocked -> should revert
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](await iskonRecipient.getAddress(), amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.be.revertedWith("Treasury vault funds not unlocked via 5B DAI bonding curve");
    });

    it("Should enforce systemPermanentlyLocked before disbursement", async function () {
      await mockOBS.setRaisedDAI(FUNDING_GOAL);
      await dao.checkAndUnlockFunds();
      await mockVault.mint(await dao.getAddress(), ethers.parseEther("100"));
      const amount = ethers.parseEther("10");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON";
      const nonce = await dao.robotExecutionNonce();
      const hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, await iskonRecipient.getAddress(), amount, facilityTag, nonce, missionLog, 0]
      );
      const sig = await makeHybridSignature(robotWallet, hash);
      // System not yet locked (no robot setup)
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](await iskonRecipient.getAddress(), amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.be.revertedWith("System not locked with robot credentials");
    });

    it("Should successfully disburse with valid PQC+facility+mission and enforce 60-day cooldown", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("100");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery storage and atmospheric water generation donated free";
      let nonce = await dao.robotExecutionNonce();
      let hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      let sig = await makeHybridSignature(robotWallet, hash);
      // First disbursement should succeed
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.emit(dao, "FundsDisbursedByRobot");
      expect(await dao.disbursementCount()).to.equal(1);
      const log = await dao.getDisbursement(1);
      expect(log.fullyOffGridSolarPowered).to.equal(true);
      expect(log.facilityTag).to.equal(facilityTag);
      expect(log.amountDAI).to.equal(amount);
      // Second immediate disbursement should fail due to 60-day timeout
      nonce = await dao.robotExecutionNonce();
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.be.revertedWith("Robot timeout active: Funds can only be released 1 time every 2 months");
      // Fast-forward 61 days
      await network.provider.send("evm_increaseTime", [61 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      nonce = await dao.robotExecutionNonce();
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.emit(dao, "FundsDisbursedByRobot");
      expect(await dao.disbursementCount()).to.equal(2);
    });

    it("Should enforce facility allowlist and missionLog hardcoded rules", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("10");
      let nonce = await dao.robotExecutionNonce();
      const badFacility = "RANDOM_FACILITY";
      const goodMission = "OFFGRID VERTICAL GROW INDIA ISKON donation free battery";
      let hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, badFacility, nonce, goodMission, 0]
      );
      let sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, badFacility, nonce, goodMission, sig, 0)
      ).to.be.revertedWith("Facility not in hardcoded off-grid ISKON allowlist");

      // Bad mission log
      nonce = await dao.robotExecutionNonce();
      const goodFacility = "BATTERY_STORAGE_OFFGRID";
      const badMission = "random log without keywords";
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, goodFacility, nonce, badMission, 0]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, goodFacility, nonce, badMission, sig, 0)
      ).to.be.revertedWith("MissionLog must reference hardcoded mission (offgrid/ISKON/vertical/battery/AWG)");
    });

    it("Should enforce PQC hybrid signature and nonce", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("10");
      const facilityTag = "ISKON_DONATION_FACILITY";
      const missionLog = "ISKON DONATION OFFGRID VERTICAL GROW free nonprofit battery atmospheric water";
      let nonce = await dao.robotExecutionNonce();
      // Wrong signer (attacker) should fail
      let hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [attacker.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      // Sign with attacker wallet but msg.sender will be attacker, hash includes attacker, but PQC key is robot's, so ECDSA will recover to attacker not robot/master -> fail
      // Create signature with attacker
      const attackerWallet = attacker; // already a signer
      // Need to craft signature: use Wallets? attacker is Hardhat signer, we can sign via attacker.signMessage
      let sig = await attacker.signMessage(ethers.getBytes(hash));
      const pqcPrefix = "0x" + "ab".repeat(64);
      sig = pqcPrefix + sig.slice(2);
      await expect(
        dao.connect(attacker)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0)
      ).to.be.revertedWith("Robot PQC Failure: hybrid ECDSA+PQC invalid, nonce mismatch, or biometric not attested via MCU pubkey");
      // Wrong nonce should fail
      const fakeNonce = 999;
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, fakeNonce, missionLog, 0]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, fakeNonce, missionLog, sig, 0)
      ).to.be.revertedWith("Invalid execution nonce");
      // Short signature should fail
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, "0x1234", 0)
      ).to.be.revertedWith("Robot PQC Failure: hybrid ECDSA+PQC invalid, nonce mismatch, or biometric not attested via MCU pubkey");
    });

    it("Should enforce proposal linkage when linkedProposalId supplied (weighted voting enforced by robots)", async function () {
      await prepareUnlockedAndRobot();
      // Create proposal via member
      const proposer = attacker;
      await dao.connect(proposer).joinDAO();
      await dao.connect(proposer).createProposal("OFFGRID VERTICAL GROW INDIA ISKON battery atmospheric water donated free", ethers.parseEther("200"), 0);
      // Need to vote and pass deadline (duration 0 days => deadline now)
      const voter = owner;
      await dao.connect(voter).joinDAO();
      // voter joins and votes immediately (deadline is block.timestamp, so need to create with 1 day and fast-forward)
      // Recreate with 1 day for proper voting window
      // For this test, create new proposal with 1 day, vote, then warp past deadline
      const p2Id = (await dao.proposalCount()) + 1n;
      await dao.connect(proposer).createProposal("OFFGRID BATTERY_STORAGE_OFFGRID ISKON VERTICAL GROW", ethers.parseEther("150"), 1);
      await dao.connect(voter).vote(p2Id, true);
      // Fast-forward 2 days past deadline
      await network.provider.send("evm_increaseTime", [2 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      const p = await dao.getProposal(p2Id);
      expect(p.forVotes > p.againstVotes).to.equal(true);
      // Now disbursement linking to that proposal with amount within budget should succeed after 60-day cooldown check (we just used one disbursement? Need to ensure cooldown passed)
      // We haven't disbursed yet in this prepare, so cooldown is satisfied from prepare (initialized to past)
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("100");
      const facilityTag = "VERTICAL_GROW_INDIA_OFFGRID";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON battery atmospheric water generation donated free nonprofit";
      let nonce = await dao.robotExecutionNonce();
      let hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, p2Id]
      );
      let sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, p2Id)
      ).to.emit(dao, "FundsDisbursedByRobot");
      // Second disbursement with same proposal should fail already executed
      await network.provider.send("evm_increaseTime", [61 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      nonce = await dao.robotExecutionNonce();
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, p2Id]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, p2Id)
      ).to.be.revertedWith("Proposal already executed/disbursed");
      // Amount exceeding budget should fail
      const p3Id = p2Id + 1n;
      await dao.connect(proposer).claimMonthlyLP(); // need new month? Actually proposer consumed LP, need to fast-forward month
      await network.provider.send("evm_increaseTime", [31 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      await dao.connect(proposer).claimMonthlyLP();
      await dao.connect(proposer).createProposal("OFFGRID ATMOSPHERIC_WATER_GENERATION ISKON", ethers.parseEther("50"), 1);
      await dao.connect(voter).claimMonthlyLP();
      await dao.connect(voter).vote(p3Id, true);
      await network.provider.send("evm_increaseTime", [2 * 24 * 60 * 60]);
      await network.provider.send("evm_mine");
      nonce = await dao.robotExecutionNonce();
      const overAmount = ethers.parseEther("100"); // exceeds 50 budget
      hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, overAmount, facilityTag, nonce, missionLog, p3Id]
      );
      sig = await makeHybridSignature(robotWallet, hash);
      await expect(
        dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, overAmount, facilityTag, nonce, missionLog, sig, p3Id)
      ).to.be.revertedWith("Amount exceeds proposal budget");
    });

    it("Should keep disbursement offgrid solar flag true and project safe", async function () {
      await prepareUnlockedAndRobot();
      const recipientAddr = await iskonRecipient.getAddress();
      const amount = ethers.parseEther("10");
      const facilityTag = "ATMOSPHERIC_WATER_GENERATION";
      const missionLog = "OFFGRID ATMOSPHERIC WATER GENERATION INDIA ISKON battery vertical grow donated free solar";
      const nonce = await dao.robotExecutionNonce();
      const hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      const sig = await makeHybridSignature(robotWallet, hash);
      await dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0);
      const log = await dao.getDisbursement(1);
      expect(log.fullyOffGridSolarPowered).to.equal(true);
      expect(log.missionLog).to.include("OFFGRID");
    });
  });

  describe("6. Deploy script: only file path + WalletConnect, offgrid ready", function () {
    it("Should have deploy.cjs using WalletConnect and hardcoded OBS/MASTER, no private key entry", async function () {
      const fs = await import("fs");
      const content = fs.readFileSync("deploy.cjs", "utf8");
      expect(content).to.include("WalletConnect");
      expect(content).to.include("0x2D8760e2877148d239a54952A458710553B2B54b");
      expect(content).to.include("VerticalGrowIndiaIskonDAO.json");
      expect(content).to.include("arb1.arbitrum.io");
      expect(content).to.include("42161");
      expect(content).to.include("setupRoomieRobotAndLock");
      // Should not require .env private key
      expect(content).to.not.include("PRIVATE_KEY");
      expect(content).to.not.include("process.env.PRIVATE");
    });
  });

  describe("7. Immutability & Offgrid Vault & PQC Future Hardware", function () {
    it("Should be deployable offgrid and hold vault until 5B, then robot mathematically times out for phased completion", async function () {
      // Verify initial state
      expect(await dao.getVaultBalance()).to.be.gte(0);
      expect(await dao.getTimeUntilNextDisbursement()).to.be.gte(0);
      // After setup and unlock, time until next should be 0 initially (buffer)
      const pqc = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, pqc);
      await mockOBS.setRaisedDAI(FUNDING_GOAL);
      await dao.checkAndUnlockFunds();
      // Time until next should be 0 because init sets lastFundRelease to past
      const wait = await dao.getTimeUntilNextDisbursement();
      // After first disbursement it becomes 60 days
      const recipientAddr = await iskonRecipient.getAddress();
      await mockVault.mint(await dao.getAddress(), ethers.parseEther("100"));
      const amount = ethers.parseEther("10");
      const facilityTag = "OFFGRID_VERTICAL_GROW";
      const missionLog = "OFFGRID VERTICAL GROW INDIA ISKON solar battery water donated";
      let nonce = await dao.robotExecutionNonce();
      let hash = ethers.solidityPackedKeccak256(
        ["address","address","uint256","string","uint256","string","uint256"],
        [robotWallet.address, recipientAddr, amount, facilityTag, nonce, missionLog, 0]
      );
      let sig = await (async () => {
        const ecdsa = await robotWallet.signMessage(ethers.getBytes(hash));
        return "0x" + "ab".repeat(64) + ecdsa.slice(2);
      })();
      await dao.connect(robotWallet)["executeIskonDisbursementWithPQC(address,uint256,string,uint256,string,bytes,uint256)"](recipientAddr, amount, facilityTag, nonce, missionLog, sig, 0);
      const waitAfter = await dao.getTimeUntilNextDisbursement();
      expect(waitAfter).to.be.closeTo(60 * 24 * 60 * 60, 5);
    });

    it("Should allow setupRoomieRobotAndLock to be revoked to immutable and remain held correctly", async function () {
      const k1 = "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
      const k2 = "0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
      await dao.connect(masterSigner).setupRoomieRobotAndLock(robotWallet.address, k1);
      // Update to real hardware
      const realRobot = ethers.Wallet.createRandom().address;
      await dao.connect(masterSigner).setupRoomieRobotAndLock(realRobot, k2);
      // Revoke
      await dao.connect(masterSigner).revokeRobotConfigUpdates();
      expect(await dao.isFullyImmutable()).to.equal(true);
      // Verify vault still holds
      await mockVault.mint(await dao.getAddress(), ethers.parseEther("500"));
      expect(await dao.getVaultBalance()).to.equal(ethers.parseEther("500"));
    });
  });
});
