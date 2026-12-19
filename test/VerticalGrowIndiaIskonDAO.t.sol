// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../contracts/VerticalGrowIndiaIskonDAO.sol";
import "../contracts/test/WotsHarness.sol";

contract MockERC20VaultForge is IERC20 {
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowances;
    function mint(address to, uint256 amount) external { balances[to] += amount; }
    function transfer(address recipient, uint256 amount) external override returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount; balances[recipient] += amount; return true;
    }
    function transferFrom(address sender, address recipient, uint256 amount) external override returns (bool) {
        if (sender != msg.sender) {
            require(allowances[sender][msg.sender] >= amount, "Insufficient allowance");
            allowances[sender][msg.sender] -= amount;
        }
        require(balances[sender] >= amount, "Insufficient");
        balances[sender] -= amount; balances[recipient] += amount; return true;
    }
    function balanceOf(address account) external view override returns (uint256) { return balances[account]; }
}

contract VerticalGrowIndiaIskonDAOTest is Test {
    VerticalGrowIndiaIskonDAO dao;
    MockERC20VaultForge vaultToken;
    WotsHarness harness;

    address masterController = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address iskonFacility = address(0x444);
    uint256 constant ROBOT_PRIV = 0x9999999999999999999999999999999999999999999999999999999999999999;
    address robot = vm.addr(ROBOT_PRIV);
    uint256 constant FUNDING = 5_000_000_000 * 10**18;

    bytes32[67] robotSk;
    bytes robotPk;
    uint256 memberNonce;
    uint256 keySeed = 0x2000;

    function setUp() public {
        vm.warp(1700000000); // real-world-like timestamp so the 60-day buffer initializes correctly
        (robotSk, robotPk) = wotsKey(0x1234);
        harness = new WotsHarness();
        vaultToken = new MockERC20VaultForge();
        dao = new VerticalGrowIndiaIskonDAO(address(vaultToken), robotPk, masterController);
        vm.deal(masterController, 100 ether);
        vm.deal(robot, 10 ether);
    }

    // ── WOTS helpers mirroring the JS implementation ──────────────────────────────────────
    function wotsKey(uint256 seed) internal pure returns (bytes32[67] memory sk, bytes memory pk) {
        for (uint256 i = 0; i < 67; i++) {
            sk[i] = keccak256(abi.encodePacked(bytes32(seed), i));
            bytes32 h = sk[i];
            for (uint256 j = 0; j < 15; j++) h = keccak256(abi.encodePacked(h));
            pk = abi.encodePacked(pk, h);
        }
    }

    function wotsSign(bytes32 messageHash, bytes32[67] memory sk) internal pure returns (bytes memory sig) {
        uint256[64] memory d;
        uint256 sum;
        uint256 m = uint256(messageHash);
        for (uint256 j = 0; j < 32; j++) {
            uint256 b = (m >> (8 * (31 - j))) & 0xff;
            d[2 * j] = b >> 4;
            d[2 * j + 1] = b & 0x0f;
            sum += (15 - (b >> 4)) + (15 - (b & 0x0f));
        }
        uint256[3] memory c;
        c[0] = (sum >> 8) & 0x0f;
        c[1] = (sum >> 4) & 0x0f;
        c[2] = sum & 0x0f;
        for (uint256 i = 0; i < 67; i++) {
            uint256 a = i < 64 ? d[i] : c[i - 64];
            bytes32 h = sk[i];
            for (uint256 j = 0; j < a; j++) h = keccak256(abi.encodePacked(h));
            sig = abi.encodePacked(sig, h);
        }
    }

    function hybrid(bytes32 messageHash, bytes32[67] memory sk, bytes memory pk, bytes memory nextPk, uint256 priv) internal pure returns (bytes memory) {
        bytes32 digest = keccak256(abi.encodePacked(messageHash, keccak256(nextPk)));
        bytes32 ethHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(priv, ethHash);
        return abi.encodePacked(wotsSign(digest, sk), pk, nextPk, abi.encodePacked(r, s, v));
    }

    function freshPk() internal returns (bytes memory pk) {
        bytes32[67] memory tmp;
        (tmp, pk) = wotsKey(keySeed++);
    }

    function unlock() internal {
        vm.mockCall(
            dao.OBS_TOKEN_ADDRESS(),
            abi.encodeWithSelector(IBindingCurveToken.totalDaiCollected.selector),
            abi.encode(FUNDING)
        );
        dao.checkAndUnlockFunds();
    }

    function approveAndPassProposal(uint256 budget) internal returns (uint256 id) {
        address member = address(uint160(0x1000 + memberNonce++));
        vm.prank(masterController); dao.approveMember(member);
        vm.prank(member); dao.joinDAO();
        vm.prank(member); dao.createProposal("OFFGRID VERTICAL GROW INDIA ISKON solar", budget, 1);
        id = dao.proposalCount();
        vm.prank(member); dao.vote(id, true);
        vm.warp(block.timestamp + 2 days);
    }

    // ── Tests ─────────────────────────────────────────────────────────────────────────────
    function test_DeploymentConstants() public view {
        assertEq(dao.MASTER_CONTROLLER_WALLET(), masterController);
        assertEq(dao.masterController(), masterController);
        assertEq(dao.OBS_TOKEN_ADDRESS(), 0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8);
        assertEq(dao.PQC_WOTS_VERIFIER(), 0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92);
        assertEq(dao.DORMS_PER_FACILITY(), 10_000);
        assertFalse(dao.membershipOpen());
        assertEq(dao.ALLOWED_INGREDIENT_COUNT(), 114);
        assertTrue(dao.isAllowedIngredient("Jackfruit"));
        assertFalse(dao.isAllowedIngredient("Jack"));
        assertEq(dao.FUNDING_GOAL_DAI(), FUNDING);
        assertEq(dao.MONTHLY_LP_GRANT(), 100 ether);
        assertEq(dao.PROPOSAL_COST_LP(), 50 ether);
        assertEq(dao.SPENDING_COOLDOWN(), 60 days);
        assertEq(dao.REVOKE_DELAY(), 7 days);
        assertEq(dao.MASTER_TRANSFER_DELAY(), 2 days);
        (uint256 len, uint256 pkBytes, uint256 hybridBytes) = dao.getWotsParams();
        assertEq(len, 67);
        assertEq(pkBytes, 2144);
        assertEq(hybridBytes, 6497);
    }

    function test_MemberJoinAndMonthlyLpExpiry() public {
        address newMember = address(0x111);
        vm.prank(masterController); dao.approveMember(newMember);
        vm.prank(newMember); dao.joinDAO();
        assertEq(dao.getVotingPower(newMember), 100 ether);
        vm.warp(block.timestamp + 31 days);
        assertEq(dao.getVotingPower(newMember), 0, "LP should expire after 30 days");
        vm.prank(newMember); dao.claimMonthlyLP();
        assertEq(dao.getVotingPower(newMember), 100 ether);
    }

    function test_ProposalCostAndWeightedVoting() public {
        address member = address(0x111);
        vm.prank(masterController); dao.approveMember(member);
        vm.prank(member); dao.joinDAO();
        vm.prank(member); dao.createProposal("OFFGRID VERTICAL GROW INDIA ISKON solar", 100 ether, 7);
        assertEq(dao.getVotingPower(member), 50 ether);
        address voter = address(0x222);
        vm.prank(masterController); dao.approveMember(voter);
        vm.prank(voter); dao.joinDAO();
        vm.prank(voter); dao.vote(1, true);
        assertEq(dao.getVotingPower(voter), 0);
        (,, , , uint256 forVotes, uint256 againstVotes, , , ) = dao.proposals(1);
        assertEq(forVotes, 100 ether);
        assertEq(againstVotes, 0);
    }

    function test_ProposalMissionAlignmentEnforced() public {
        address m = address(0x333);
        vm.prank(masterController); dao.approveMember(m);
        vm.prank(m); dao.joinDAO();
        vm.expectRevert("Proposal must align with off-grid ISKON mission");
        vm.prank(m); dao.createProposal("random no keywords here proposal", 10 ether, 7);
    }

    function test_MasterRobotLockRevocationDelayAndImmutability() public {
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        assertEq(dao.connectedRoomieRobotAddress(), robot);
        assertEq(dao.roomiePqcPubkeyHash(), keccak256(robotPk));
        assertTrue(dao.systemPermanentlyLocked());
        assertTrue(dao.robotConfigUpdatable());
        vm.expectRevert("Revoke delay active: 7 days after last config change");
        vm.prank(masterController); dao.revokeRobotConfigUpdates();
        vm.warp(block.timestamp + 8 days);
        vm.prank(masterController); dao.revokeRobotConfigUpdates();
        assertFalse(dao.robotConfigUpdatable());
        assertTrue(dao.isFullyImmutable());
        vm.expectRevert("Robot configuration updates permanently locked");
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        vm.expectRevert("Unauthorized: Master Controller only");
        dao.setupRoomieRobotAndLock(robot, robotPk);
    }

    function test_MasterRotationTwoStep() public {
        vm.expectRevert("Unauthorized: Master Controller only");
        dao.queueMasterTransfer(address(0x555));
        vm.prank(masterController); dao.queueMasterTransfer(address(0x555));
        vm.expectRevert("Master transfer delay active");
        vm.prank(address(0x555)); dao.acceptMasterControl();
        vm.warp(block.timestamp + 3 days);
        vm.prank(address(0x555)); dao.acceptMasterControl();
        assertEq(dao.masterController(), address(0x555));
    }

    function test_BondingCurveUnlock() public {
        assertFalse(dao.fundsUnlocked());
        vm.mockCall(dao.OBS_TOKEN_ADDRESS(), abi.encodeWithSelector(IBindingCurveToken.totalDaiCollected.selector), abi.encode(uint256(1000 ether)));
        assertFalse(dao.checkAndUnlockFunds());
        unlock();
        assertTrue(dao.fundsUnlocked());
        assertTrue(dao.isFundsUnlockedView());
    }

    function test_WotsVerificationOnChain() public view {
        bytes32 messageHash = keccak256("production message");
        bytes memory sig = wotsSign(messageHash, robotSk);
        assertTrue(harness.verify(messageHash, sig, robotPk));
        assertFalse(harness.verify(keccak256("other message"), sig, robotPk));
        bytes32[67] memory otherSk;
        bytes memory otherPk;
        (otherSk, otherPk) = wotsKey(0x999);
        assertFalse(harness.verify(messageHash, sig, otherPk));
    }

    function test_DisbursementWithHybridAndTimeout() public {
        unlock();
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        vaultToken.mint(address(dao), 10000 ether);
        uint256 id = approveAndPassProposal(1000 ether);

        uint256 amount = 100 ether;
        string memory tag = "VERTICAL_GROW_INDIA_OFFGRID";
        string memory log = "OFFGRID VERTICAL GROW INDIA ISKON battery atmospheric water donated free";
        // Key chain: setUp used seed 0x1234; each successful action rotates to the next key.
        (bytes32[67] memory sk2, bytes memory pk2) = wotsKey(0x1235);
        (, bytes memory pk3) = wotsKey(0x1236);
        uint256 nonce = dao.robotExecutionNonce();
        bytes32 h = keccak256(abi.encodePacked(robot, iskonFacility, amount, tag, nonce, log, id));

        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, amount, tag, nonce, log, hybrid(h, robotSk, robotPk, pk2, ROBOT_PRIV), id);
        assertEq(dao.disbursementCount(), 1);
        assertEq(vaultToken.balanceOf(iskonFacility), amount);

        uint256 id2 = approveAndPassProposal(1000 ether);
        nonce = dao.robotExecutionNonce();
        h = keccak256(abi.encodePacked(robot, iskonFacility, amount, tag, nonce, log, id2));
        vm.expectRevert("Robot timeout active: Funds can only be released 1 time every 2 months");
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, amount, tag, nonce, log, hybrid(h, sk2, pk2, pk3, ROBOT_PRIV), id2);

        vm.warp(block.timestamp + 61 days);
        nonce = dao.robotExecutionNonce();
        h = keccak256(abi.encodePacked(robot, iskonFacility, amount, tag, nonce, log, id2));
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, amount, tag, nonce, log, hybrid(h, sk2, pk2, pk3, ROBOT_PRIV), id2);
        assertEq(dao.disbursementCount(), 2);
    }

    function test_BadFacilityAndMissionRejected() public {
        unlock();
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        vaultToken.mint(address(dao), 1000 ether);
        uint256 id = approveAndPassProposal(1000 ether);
        uint256 nonce = dao.robotExecutionNonce();
        string memory goodLog = "OFFGRID VERTICAL GROW ISKON battery";
        bytes32 h = keccak256(abi.encodePacked(robot, iskonFacility, uint256(10 ether), "RANDOM", nonce, goodLog, id));
        vm.expectRevert("Facility not in hardcoded off-grid ISKON allowlist");
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, 10 ether, "RANDOM", nonce, goodLog, hybrid(h, robotSk, robotPk, freshPk(), ROBOT_PRIV), id);

        nonce = dao.robotExecutionNonce();
        bytes32 h2 = keccak256(abi.encodePacked(robot, iskonFacility, uint256(10 ether), "BATTERY_STORAGE_OFFGRID", nonce, "random log without keywords", id));
        vm.expectRevert("MissionLog must reference hardcoded mission (offgrid/ISKON/vertical/battery/AWG)");
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, 10 ether, "BATTERY_STORAGE_OFFGRID", nonce, "random log without keywords", hybrid(h2, robotSk, robotPk, freshPk(), ROBOT_PRIV), id);
    }

    function test_WrongWotsKeyRejected() public {
        unlock();
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        vaultToken.mint(address(dao), 1000 ether);
        uint256 id = approveAndPassProposal(1000 ether);
        uint256 nonce = dao.robotExecutionNonce();
        uint256 amount = 10 ether;
        string memory tag = "VERTICAL_GROW_INDIA_OFFGRID";
        string memory log = "OFFGRID VERTICAL GROW ISKON battery";
        bytes32 h = keccak256(abi.encodePacked(robot, iskonFacility, amount, tag, nonce, log, id));
        bytes32[67] memory wrongSk;
        bytes memory wrongPk;
        (wrongSk, wrongPk) = wotsKey(0x777);
        vm.expectRevert("Robot PQC Failure: hybrid WOTS+ECDSA invalid, nonce mismatch, or wrong key");
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, amount, tag, nonce, log, hybrid(h, wrongSk, wrongPk, freshPk(), ROBOT_PRIV), id);
    }

    function test_PauseBlocksDisbursement() public {
        unlock();
        vm.prank(masterController); dao.setupRoomieRobotAndLock(robot, robotPk);
        vm.prank(masterController); dao.setDisbursementsPaused(true);
        vaultToken.mint(address(dao), 1000 ether);
        uint256 id = approveAndPassProposal(1000 ether);
        uint256 nonce = dao.robotExecutionNonce();
        uint256 amount = 10 ether;
        string memory tag = "VERTICAL_GROW_INDIA_OFFGRID";
        string memory log = "OFFGRID VERTICAL GROW ISKON battery";
        bytes32 h = keccak256(abi.encodePacked(robot, iskonFacility, amount, tag, nonce, log, id));
        vm.expectRevert("Disbursements paused");
        vm.prank(robot);
        dao.executeIskonDisbursementWithPQC(iskonFacility, amount, tag, nonce, log, hybrid(h, robotSk, robotPk, freshPk(), ROBOT_PRIV), id);
    }
}
