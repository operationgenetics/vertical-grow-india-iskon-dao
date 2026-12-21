// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

contract MockERC20Vault {
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowances;
    function mint(address to, uint256 amount) external { balances[to] += amount; }
    function transfer(address recipient, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient balance");
        balances[msg.sender] -= amount;
        balances[recipient] += amount;
        return true;
    }
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool) {
        if (sender != msg.sender) {
            require(allowances[sender][msg.sender] >= amount, "Insufficient allowance");
            allowances[sender][msg.sender] -= amount;
        }
        require(balances[sender] >= amount, "Insufficient balance");
        balances[sender] -= amount;
        balances[recipient] += amount;
        return true;
    }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }
    function balanceOf(address account) external view returns (uint256) { return balances[account]; }
}

contract MockBindingCurve {
    uint256 public raisedDAI;
    function setRaisedDAI(uint256 _raisedDAI) external { raisedDAI = _raisedDAI; }
    function totalRaisedDAI() external view returns (uint256) { return raisedDAI; }
    function totalDaiCollected() external view returns (uint256) { return raisedDAI; }
    function WOTS_VERIFIER() external pure returns (address) { return 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588; }
}

// Combined mock that is both ERC20 and binding curve for etch at OBS address
contract MockOBSCombined {
    mapping(address => uint256) public balances;
    uint256 public raisedDAI;
    function mint(address to, uint256 amount) external { balances[to] += amount; }
    function setRaisedDAI(uint256 v) external { raisedDAI = v; }
    function totalRaisedDAI() external view returns (uint256) { return raisedDAI; }
    function totalDaiCollected() external view returns (uint256) { return raisedDAI; }
    function WOTS_VERIFIER() external pure returns (address) { return 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588; }
    function transfer(address recipient, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "Insufficient");
        balances[msg.sender] -= amount; balances[recipient] += amount; return true;
    }
    function transferFrom(address s, address r, uint256 a) external returns (bool) {
        require(balances[s] >= a, "Insufficient"); balances[s]-=a; balances[r]+=a; return true;
    }
    function balanceOf(address a) external view returns (uint256) { return balances[a]; }
}
