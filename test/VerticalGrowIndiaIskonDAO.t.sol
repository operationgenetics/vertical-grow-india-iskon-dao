// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../contracts/VerticalGrowIndiaIskonDAO.sol";

contract MockBindingCurve is IBindingCurveToken {
    uint256 public raisedDAI;
    function setRaisedDAI(uint256 _raisedDAI) external { raisedDAI = _raisedDAI; }
    function totalRaisedDAI() external view override returns (uint256) { return raisedDAI; }
}

contract MockERC20Vault is IERC20 {
    mapping(address => uint256) public balances;
    function mint(address to, uint256 amount) external { balances[to] += amount; }
    function transfer(address recipient, uint256 amount) external override returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount;
        balances[recipient] += amount;
        return true;
    }
    function balanceOf(address account) external view override returns (uint256) { return balances[account]; }
}

contract VerticalGrowIndiaIskonDAOTest is Test {
    VerticalGrowIndiaIskonDAO dao;
    MockBindingCurve bindingCurve;
    MockERC20Vault vaultToken;

    address masterController = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address roomieBot = address(0x999);
    bytes initialDaoPqcKey = hex"feedfacefeedface";
    bytes roomiePqcKey = hex"deadbeefdeadbeef";

    function setUp() public {
        vaultToken = new MockERC20Vault();
        bindingCurve = new MockBindingCurve();
        dao = new VerticalGrowIndiaIskonDAO(address(vaultToken), initialDaoPqcKey);
    }

    function test_MasterControllerRegistration() public {
        assertTrue(dao.members(masterController));
        assertEq(dao.getVotingPower(masterController), 100 * 10**18);
    }

    function test_MasterControllerRobotLockAndRevocation() public {
        vm.startPrank(masterController);
        dao.setupRoomieRobotAndLock(roomieBot, roomiePqcKey);
        assertEq(dao.connectedRoomieRobotAddress(), roomieBot);
        assertTrue(dao.systemPermanentlyLocked());

        dao.revokeRobotConfigUpdates();
        assertFalse(dao.robotConfigUpdatable());
        vm.stopPrank();
    }
}
