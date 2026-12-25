// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../contracts/VerticalGrowIndiaIskonDAO.sol";

contract MockOBS {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalDaiCollected;
    uint256 public daiReserve;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function setTotalDaiCollected(uint256 v) external { totalDaiCollected = v; }
    function setDaiReserve(uint256 v) external { daiReserve = v; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s]=a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a, "bal"); balanceOf[msg.sender]-=a; balanceOf[to]+=a; return true;
    }
    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        require(balanceOf[f] >= a, "bal");
        uint256 al = allowance[f][msg.sender]; require(al >= a, "al");
        allowance[f][msg.sender] = al - a; balanceOf[f]-=a; balanceOf[to]+=a; return true;
    }
}

contract MockPQC {
    bool public result;
    function setResult(bool r) external { result = r; }
    function verify(bytes32, bytes calldata, bytes calldata) external view returns (bool) { return result; }
    function verify(bytes32, bytes calldata, bytes32) external view returns (bool) { return result; }
}

contract VerticalGrowIndiaIskonDAOSpecTest is Test {
    VerticalGrowIndiaIskonDAO dao;
    MockOBS obs;
    MockPQC pqc;

    address constant OBS_ADDR = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address constant PQC_ADDR = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address constant ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address robot = address(0xB07);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address payee = address(0xBEEF);

    function setUp() public {
        obs = new MockOBS();
        pqc = new MockPQC();
        vm.etch(OBS_ADDR, address(obs).code);
        vm.etch(PQC_ADDR, address(pqc).code);
        // copy storage slots? no - etch copies code only; we interact through OBS_ADDR/PQC_ADDR.
        // Re-bind helpers by using the etched addresses via vm.store is messy; instead
        // deploy mocks at those addresses using vm.etch+vm.store not needed: we'll call via the addresses.
        // Easier: use vm.mockCall for reads and deal balances via store.
        dao = new VerticalGrowIndiaIskonDAO(); // zero-arg constructor
    }

    function test_spec_constants() public view {
        assertEq(dao.OBS_TOKEN(), OBS_ADDR);
        assertEq(dao.PQC_VERIFIER(), PQC_ADDR);
        assertEq(dao.ROBOT_ADMIN(), ADMIN);
        assertEq(dao.BONDING_CURVE_THRESHOLD_DAI(), 5_000_000_000 * 1e18);
        assertEq(dao.LP_MONTHLY_AMOUNT(), 100 * 1e18);
        assertEq(dao.PROPOSAL_COST_LP(), 50 * 1e18);
        assertEq(dao.EPOCH_SECONDS(), 30 days);
        assertEq(dao.BIMONTHLY_INTERVAL(), 60 days);
        assertEq(dao.MIN_TRANCHE_INTERVAL(), 60 days);
        assertEq(dao.MAX_BIMONTHLY_BPS(), 1000);
    }

    function test_zero_arg_constructor_and_setup_immediately() public {
        // constructor already ran in setUp with zero args
        assertEq(dao.robotAdmin(), ADMIN);
        assertFalse(dao.configUpdatesRevoked());
        // setup callable immediately after deploy by ROBOT_ADMIN
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(robot, bytes("pk"));
        assertEq(dao.roomieRobot(), robot);
        assertTrue(dao.robotConfigured());
        assertEq(dao.daoPqcPublicKey(), keccak256(bytes("pk")));
    }

    function test_setup_only_admin() public {
        vm.prank(alice);
        vm.expectRevert(bytes("Unauthorized: Robot admin only"));
        dao.setupRoomieRobotAndLock(robot, bytes("pk"));
    }

    function test_update_and_revoke() public {
        vm.startPrank(ADMIN);
        dao.setupRoomieRobotAndLock(robot, bytes("pk1"));
        dao.updateDaoPqcPublicKey(bytes("pk2"));
        assertEq(dao.daoPqcPublicKey(), keccak256(bytes("pk2")));
        dao.revokeAndUpdatePermissions();
        assertTrue(dao.configUpdatesRevoked());
        assertTrue(dao.isImmutable());
        vm.expectRevert(bytes("Config updates already revoked"));
        dao.updateDaoPqcPublicKey(bytes("pk3"));
        vm.stopPrank();
    }

    function test_membership_monthly_lp_and_epoch_expiry() public {
        vm.prank(alice);
        dao.joinDAO();
        assertTrue(dao.isMember(alice));
        assertEq(dao.memberCount(), 1);
        // got 100 LP for current epoch
        uint256 epoch = dao.getCurrentEpoch();
        assertEq(dao.getVotingWeight(alice), 100 * 1e18);
        // cannot claim again same epoch
        vm.prank(alice);
        vm.expectRevert(bytes("Already claimed this epoch"));
        dao.claimMonthlyLP();
        // next epoch: old epoch LP not usable as current weight, but can claim new
        vm.warp(block.timestamp + 31 days);
        uint256 epoch2 = dao.getCurrentEpoch();
        assertTrue(epoch2 != epoch);
        assertEq(dao.getVotingWeight(alice), 0); // expired / not present for new epoch
        vm.prank(alice);
        dao.claimMonthlyLP();
        assertEq(dao.getVotingWeight(alice), 100 * 1e18);
        // old epoch balance still stored but not current
        assertEq(dao.monthlyLpBalance(alice, epoch), 100 * 1e18);
    }

    function test_proposal_cost_50lp_and_one_lp_one_vote() public {
        vm.prank(alice); dao.joinDAO();
        vm.prank(bob); dao.joinDAO();
        // bob votes; alice creates proposal costing 50 LP
        vm.prank(alice);
        uint256 id = dao.createProposal("grow food", 7);
        assertEq(dao.getVotingWeight(alice), 50 * 1e18); // 100 - 50
        // alice can vote with remaining 50
        vm.prank(alice); dao.vote(id, true);
        // bob votes no with full 100
        vm.prank(bob); dao.vote(id, false);
        (,,,,,,uint256 deadline,uint256 yes,uint256 no,bool finalized,bool passed,) = dao.proposals(id);
        assertEq(yes, 50 * 1e18);
        assertEq(no, 100 * 1e18);
        assertEq(deadline, block.timestamp + 7 days);
        assertFalse(finalized);
        assertFalse(passed);
        // finalize after deadline
        vm.warp(block.timestamp + 8 days);
        dao.finalizeProposal(id);
        (,,,,,,,,, bool finalized2, bool passed2,) = dao.proposals(id);
        assertTrue(finalized2);
        assertFalse(passed2); // no won
    }

    function test_fake_dai_deposit_disabled() public {
        vm.expectRevert(bytes("Use real OBS bonding curve; fake DAI deposit disabled"));
        dao.depositDAI(1, address(0));
    }

    function test_bonding_curve_reads_totalDaiCollected_then_daiReserve() public {
        // mock OBS token at OBS_ADDR
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("totalDaiCollected()"), abi.encode(uint256(5_000_000_000 * 1e18)));
        assertEq(dao.bondingCurveRaised(), 5_000_000_000 * 1e18);
        assertTrue(dao.fundsUnlocked());

        // fallback to daiReserve when totalDaiCollected returns 0
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("totalDaiCollected()"), abi.encode(uint256(0)));
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("daiReserve()"), abi.encode(uint256(5_000_000_000 * 1e18)));
        assertEq(dao.bondingCurveRaised(), 5_000_000_000 * 1e18);
        assertTrue(dao.fundsUnlocked());

        // below threshold
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("totalDaiCollected()"), abi.encode(uint256(100)));
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("daiReserve()"), abi.encode(uint256(100)));
        assertFalse(dao.fundsUnlocked());
    }

    function test_robot_spend_requires_hybrid_auth_and_60day_gate() public {
        vm.warp(1700000000); // realistic timestamp (past 60 days from epoch)
        // setup robot
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(robot, bytes("pk"));

        // create funded proposal and pass
        vm.prank(alice); dao.joinDAO();
        vm.prank(alice);
        uint256 pid = dao.createFundedProposal("build farm", payee, 100 ether, 2, 7);
        vm.prank(alice); dao.vote(pid, true);
        vm.warp(block.timestamp + 8 days);
        dao.finalizeProposal(pid);

        // unlock bonding curve
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("totalDaiCollected()"), abi.encode(uint256(5_000_000_000 * 1e18)));
        // fund vault balance
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("balanceOf(address)", address(dao)), abi.encode(uint256(1000 ether)));
        vm.mockCall(OBS_ADDR, abi.encodeWithSignature("transfer(address,uint256)", payee, 50 ether), abi.encode(true));

        // PQC verifier returns true
        vm.mockCall(PQC_ADDR, abi.encodeWithSignature("verify(bytes32,bytes,bytes)"), abi.encode(true));

        // activate project
        uint256 nonce = dao.robotNonce();
        bytes memory sig = bytes("sig");
        vm.prank(robot);
        uint256 projectId = dao.robotActivateProject(pid, nonce, sig);
        assertEq(projectId, 1);

        // wrong sender fails
        nonce = dao.robotNonce();
        vm.prank(alice);
        vm.expectRevert(bytes("Only robot"));
        dao.authorizeBimonthlySpend(projectId, 50 ether, "m1", nonce, sig);

        // correct robot+PQC works for first tranche
        vm.prank(robot);
        dao.authorizeBimonthlySpend(projectId, 50 ether, "m1", nonce, sig);

        // second tranche too soon (60 day gate)
        nonce = dao.robotNonce();
        vm.prank(robot);
        vm.expectRevert(bytes("Auth too soon (60 days)"));
        dao.authorizeBimonthlySpend(projectId, 50 ether, "m2", nonce, sig);

        // after 60 days works
        vm.warp(block.timestamp + 61 days);
        vm.prank(robot);
        dao.authorizeBimonthlySpend(projectId, 50 ether, "m2", nonce, sig);

        (,,,, uint8 milestones, uint8 done,, bool completed) = dao.projects(projectId);
        assertEq(milestones, 2);
        assertEq(done, 2);
        assertTrue(completed);
    }
}
