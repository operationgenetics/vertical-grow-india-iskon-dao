// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

import "./libraries/Wots.sol";

/**
 * @title VerticalGrowIndiaIskonDAO
 * @notice Off-grid, fully autonomous DAO for Vertical Grow India – 100% nonprofit donation to ISKCON.
 * @dev Hardcoded mission: off-grid vertical grows, battery storage, atmospheric water generation in India,
 *      donated free to ISKCON. All funds locked until OBS bonding curve hits 5B DAI. Robot-enforced.
 *
 * Security model (Arbitrum One, native on-chain) — HYBRID, both halves required:
 *  1. Post-quantum: a self-contained WOTS (w=16, len=67) signature over the nonce-bound message hash,
 *     verified on-chain by {Wots}. The 2144-byte public key is never stored whole; only its keccak256
 *     commitment is stored on-chain. A key rotation invalidates old signatures automatically.
 *  2. Classical: a secp256k1 ECDSA signature (last 65 bytes) recovering to the configured robot/master
 *     address. Front-running is prevented because msg.sender and the nonce are inside the signed hash.
 *
 *  No biometric data is ever placed on-chain — only the WOTS public-key commitment. Biometrics remain
 *  hard-locked on the Roomie MCU; the MCU signs with the WOTS secret key it holds.
 *
 * Governance/key safety:
 *  - The master controller may be a multisig Safe (injected at construction), and supports a delayed
 *    two-step transfer (queue -> accept) so a lost/compromised key can be rotated.
 *  - `revokeRobotConfigUpdates()` is subject to a 7-day delay after the last config change, giving a
 *    window to react to a compromised key before the contract becomes fully immutable.
 *  - `disbursementsPaused` allows the master to halt spending in an emergency while updates are open.
 *
 * Vault: contract holds the OBS ERC20 (0x0EBa...9eAc8). Funds can only leave via a robot-driven,
 *        proposal-linked disbursement after the 5B DAI bonding-curve unlock and a 60-day cooldown
 *        (max one disbursement every two months). ETH is not accepted; accidental ETH can be swept.
 */
interface IBindingCurveToken {
    function totalDaiCollected() external view returns (uint256);
    function totalRaisedDAI() external view returns (uint256);
    function WOTS_VERIFIER() external view returns (address);
}

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract VerticalGrowIndiaIskonDAO {
    struct Proposal {
        uint256 id;
        address proposer;
        string description;
        uint256 requiredBudgetDAI;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 deadline;
        uint256 costPaidLP;
        bool executed;
    }

    struct DisbursementLog {
        uint256 disbursementId;
        address recipient;
        uint256 amountDAI;
        string facilityTag;
        uint256 timestamp;
        bool fullyOffGridSolarPowered;
        uint256 linkedProposalId;
        string missionLog;
    }

    // ── Hardcoded immutable authorities and tokens ──────────────────────────────────────────
    address public constant MASTER_CONTROLLER_WALLET = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address public constant OBS_TOKEN_ADDRESS = 0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8;
    address public constant PQC_WOTS_VERIFIER = 0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92;
    address public constant CREATOR_WALLET = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;

    IBindingCurveToken public immutable obsToken;
    IERC20 public immutable obsVaultToken;

    // ── Hardcoded mission rules (enforced by robots on-chain) ─────────────────────────────
    string public constant DAO_MISSION = "Vertical Grow India ISKCON DAO establishes fully off-grid vertical grows, battery storage, and atmospheric water generation facilities in India, donated 100 percent free and nonprofit to ISKCON. Facilities are Hindu temples with dorm housing, heated outdoor Olympic pool, meditation hall, ayurveda medical and herbs, onsite vertical grows, solar battery atmospheric water and composting toilets, fully offgrid.";
    string public constant DAO_MISSION_SHORT = "OFFGRID_VERTICAL_GROW_INDIA_ISKON_BATTERY_AWG_DONATED_FREE";
    string public constant FACILITY_RULES = "Hindu temple dorms, heated Olympic pool, 1h daily meditation (Roomie verifies), phones in dorms + landline booth, ayurveda medical/herbs, vertical-grow buffets 3x/day, offgrid solar/battery/AWG/composting toilets, 501(c)(7) members-only 21+ onsite smoking in weed-legal US states.";
    string public constant CREATOR_DORM_RULE = "Creator wallet 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e: lifetime dorm at every Hindu facility.";
    uint256 public constant DORMS_PER_FACILITY = 10_000;
    uint256 public constant MIN_AGE_YEARS = 21;
    uint256 public constant MIN_DAILY_MEDITATION_MINUTES = 60;
    uint256 public constant MEALS_PER_DAY = 3;
    // Only these ingredients may be grown/held at DAO vertical farms (packed, "|"-separated; deduped, incl. ayurveda synonyms).
    string public constant ALLOWED_INGREDIENTS = "Alkaline water|Jackfruit|Sweet potatoes|Cutie oranges|Rice|Kale|Spinach|Avocados|Kiwis|Limes|Lemons|Pineapple|Ashwagandha|Lionsmane|Portobello|Shiitake mushroom|Egg laying hens|Irish moss|Chondrus crispus|Wheat|Watermelon|Banana|Cantaloupe|Mango|Watergen|Monk fruit|Almonds|Almond milk equipment|Cherries|Mandarins|Coconut|Pumpkin|Cinnamon|Ginger|Nutmeg|Cloves|Vanilla planifolia|Goats|Sheep|Potatoes|Tomatoes|Cacao|Red seaweed|Chickpeas|Apples|Grapes|Onion|Garlic|Capsicum annuum|Pepper|Cucumbers|Parsley|Chives|Molasses|Nannochloropsis oceanica|Spirulina|Long pepper|Pippali|Black pepper|Haritaki|Bibhitaki|Amla|Amalaki|Cumin|Fennel|Coriander|Ajwain|Mustard seed|Rock salt|Neem|Turmeric|Haridra|Guduchi|Giloy|Manjistha|Kutki|Aloe vera|Kumari|Triphala|Daruharidra|Sariva|Brahmi|Shankhpushpi|Vacha|Jatamansi|Tagara|Tulsi|Mandukaparni|Gotu kola|Shatavari|Ghee|Bala|Vidari kand|Licorice|Vasaka|Kantakari|Bharangi|Nirgundi|Shallaki|Guggulu|Eranda|Dashmoola|Ashoka|Lodhra|Sandalwood|Khadira|Arjuna|Punarnava|Bhringraj|Gokshura|Shyonaka|Patala|Agnimantha|Gambhari";
    uint256 public constant ALLOWED_INGREDIENT_COUNT = 114;
    uint256 public constant FUNDING_GOAL_DAI = 5_000_000_000 * 10**18; // 5 billion DAI bonding curve unlock
    uint256 public constant MONTHLY_LP_GRANT = 100 * 10**18;
    uint256 public constant PROPOSAL_COST_LP = 50 * 10**18;
    uint256 public constant SPENDING_COOLDOWN = 60 days; // 1 disbursement every 2 months

    // ── Operational safety windows ─────────────────────────────────────────────────────────
    uint256 public constant REVOKE_DELAY = 7 days;      // wait after last key/robot change before irreversible lock
    uint256 public constant MASTER_TRANSFER_DELAY = 2 days;
    uint256 public constant WOTS_PK_LEN = 2144;          // Wots.LEN (67) * 32
    // WOTS signature (2144) || current WOTS public key (2144) || NEXT WOTS public key (2144) || ECDSA (65).
    // Publishing the next key in every signed payload rotates the on-chain key commitment after each
    // action, so every WOTS key is used exactly once (required for hash-based signature security).
    uint256 public constant HYBRID_PAYLOAD_LEN = 6497;

    uint256 public lastFundReleaseTimestamp;

    // ── Membership and weighted voting ─────────────────────────────────────────────────────
    mapping(address => bool) public members;
    address[] public memberList;
    mapping(address => mapping(uint256 => uint256)) public monthlyLPBal;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;
    mapping(address => bool) public approvedMembers;
    bool public membershipOpen = false;

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVotedOnProposal;

    // ── Bonding curve vault ───────────────────────────────────────────────────────────────
    bool public fundsUnlocked;

    // ── Master controller (rotateable; may be a multisig Safe) ──────────────────────────────
    address public masterController;
    address public pendingMaster;
    uint256 public pendingMasterAt;

    // ── Hybrid WOTS + ECDSA robot/MCU ──────────────────────────────────────────────────────
    address public connectedRoomieRobotAddress;
    bytes32 public roomiePqcPubkeyHash; // keccak256 of full WOTS public key; biometrics NEVER on-chain
    bytes32 public daoPqcPubkeyHash;    // DAO governance WOTS public-key commitment
    bool public robotConfigUpdatable = true;
    bool public systemPermanentlyLocked = false;
    bool public disbursementsPaused = false;
    uint256 public lastConfigChangeTimestamp;
    uint256 public robotExecutionNonce;
    uint256 public daoGovernanceNonce;

    // ── Disbursement vault logs ────────────────────────────────────────────────────────────
    uint256 public disbursementCount;
    mapping(uint256 => DisbursementLog) public disbursements;
    uint256 public totalFundsDisbursedDAI;

    // ── Events ────────────────────────────────────────────────────────────────────────────
    event MemberJoined(address indexed member, uint256 timestamp);
    event LPTokensIssued(address indexed member, uint256 month, uint256 amount);
    event MemberApproved(address indexed member);
    event MembershipOpenSet(bool open);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 budget, uint256 deadline, uint256 costPaid);
    event Voted(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event FundsUnlocked(uint256 totalRaisedDAI);
    event RoomieRobotLinkedAndUpdated(address indexed by, address indexed roomieRobot, bytes32 pqcPubkeyHash);
    event DaoPqcKeyUpdated(address indexed by, bytes32 newPqcKeyHash);
    event RobotConfigUpdatesRevoked(address indexed by, uint256 timestamp);
    event SystemFullyImmutable(address indexed by, uint256 timestamp);
    event DAOActionExecutedWithPQC(uint256 indexed nonce, bytes32 actionHash);
    event FundsDisbursedByRobot(address indexed recipient, uint256 amount, string facilityTag, string missionLog, uint256 nonce);
    event VaultDeposited(address indexed depositor, uint256 amount, uint256 newVaultBalance);
    event MasterTransferQueued(address indexed currentMaster, address indexed pendingMaster, uint256 executableAt);
    event MasterControlTransferred(address indexed previousMaster, address indexed newMaster);
    event DisbursementsPausedSet(bool paused, address indexed by);
    event EthSwept(address indexed to, uint256 amount);

    modifier onlyMasterController() {
        require(msg.sender == masterController, "Unauthorized: Master Controller only");
        _;
    }

    constructor(address _obsVaultTokenAddress, bytes memory _initialDaoPqcKey, address _masterController) {
        obsToken = IBindingCurveToken(OBS_TOKEN_ADDRESS);
        obsVaultToken = IERC20(_obsVaultTokenAddress == address(0) ? OBS_TOKEN_ADDRESS : _obsVaultTokenAddress);

        masterController = _masterController == address(0) ? MASTER_CONTROLLER_WALLET : _masterController;
        daoPqcPubkeyHash = _initialDaoPqcKey.length == 0
            ? keccak256(hex"00")
            : keccak256(_initialDaoPqcKey);

        // Register the master as founding member for bootstrapping.
        members[masterController] = true;
        approvedMembers[masterController] = true;
        memberList.push(masterController);
        _claimMonthlyLP(masterController);

        // Prior 60-day buffer: one disbursement is available immediately after unlock.
        lastFundReleaseTimestamp = block.timestamp > SPENDING_COOLDOWN ? block.timestamp - SPENDING_COOLDOWN : 0;
        lastConfigChangeTimestamp = block.timestamp;
    }

    // ── ETH safety ────────────────────────────────────────────────────────────────────────
    receive() external payable {
        revert("ETH not accepted: use OBS vault token");
    }

    fallback() external payable {
        revert("ETH not accepted: use OBS vault token");
    }

    /// @notice Recover ETH accidentally forced into the contract (e.g. via selfdestruct).
    function sweepETH(address payable to) external onlyMasterController {
        require(to != address(0), "Invalid recipient");
        uint256 amount = address(this).balance;
        require(amount > 0, "No ETH to sweep");
        (bool ok, ) = to.call{value: amount}("");
        require(ok, "ETH sweep failed");
        emit EthSwept(to, amount);
    }

    // ── Vault capabilities ────────────────────────────────────────────────────────────────
    function getVaultBalance() external view returns (uint256) {
        return obsVaultToken.balanceOf(address(this));
    }

    function depositVaultTokens(uint256 amount) external returns (bool) {
        require(obsVaultToken.transferFrom(msg.sender, address(this), amount), "Vault deposit failed");
        emit VaultDeposited(msg.sender, amount, obsVaultToken.balanceOf(address(this)));
        return true;
    }

    // ── Master rotation (two-step, delayed) ────────────────────────────────────────────────
    function queueMasterTransfer(address newMaster) external onlyMasterController {
        require(newMaster != address(0), "Invalid master");
        require(newMaster != masterController, "Already master");
        pendingMaster = newMaster;
        pendingMasterAt = block.timestamp;
        emit MasterTransferQueued(masterController, newMaster, block.timestamp + MASTER_TRANSFER_DELAY);
    }

    function acceptMasterControl() external {
        require(pendingMaster != address(0), "No pending transfer");
        require(msg.sender == pendingMaster, "Not pending master");
        require(block.timestamp >= pendingMasterAt + MASTER_TRANSFER_DELAY, "Master transfer delay active");
        address previous = masterController;
        masterController = pendingMaster;
        pendingMaster = address(0);
        pendingMasterAt = 0;
        emit MasterControlTransferred(previous, masterController);
    }

    function cancelMasterTransfer() external onlyMasterController {
        pendingMaster = address(0);
        pendingMasterAt = 0;
    }

    // ── Membership (gated: master-approved members only; 501(c)(7) club) ───────────────────
    function approveMember(address member) external onlyMasterController {
        require(member != address(0), "Invalid member");
        approvedMembers[member] = true;
        emit MemberApproved(member);
    }

    function setMembershipOpen(bool open) external onlyMasterController {
        membershipOpen = open;
        emit MembershipOpenSet(open);
    }

    function joinDAO() external {
        require(membershipOpen || approvedMembers[msg.sender], "Membership not approved");
        require(!members[msg.sender], "Already a member");
        members[msg.sender] = true;
        memberList.push(msg.sender);
        emit MemberJoined(msg.sender, block.timestamp);
        _claimMonthlyLP(msg.sender);
    }

    /// @dev 30-day accounting buckets (not calendar month ends). Unused LP expires with the bucket.
    function _getCurrentMonth() public view returns (uint256) {
        uint256 secondsPerMonth = 30 days;
        return (block.timestamp / secondsPerMonth) * secondsPerMonth;
    }

    function claimMonthlyLP() external {
        require(members[msg.sender], "Not a DAO member");
        _claimMonthlyLP(msg.sender);
    }

    function _claimMonthlyLP(address member) internal {
        uint256 currentMonth = _getCurrentMonth();
        require(!monthlyClaimed[member][currentMonth], "Already claimed for this month");
        monthlyClaimed[member][currentMonth] = true;
        monthlyLPBal[member][currentMonth] = MONTHLY_LP_GRANT;
        emit LPTokensIssued(member, currentMonth, MONTHLY_LP_GRANT);
    }

    function getVotingPower(address account) public view returns (uint256) {
        return monthlyLPBal[account][_getCurrentMonth()];
    }

    function createProposal(string memory description, uint256 requiredBudgetDAI, uint256 durationDays) external {
        require(members[msg.sender], "Only members can create proposals");
        require(bytes(description).length > 0, "Empty description");
        require(_proposalAlignsWithMission(description), "Proposal must align with off-grid ISKON mission");

        uint256 currentMonth = _getCurrentMonth();
        uint256 currentBalance = monthlyLPBal[msg.sender][currentMonth];
        require(currentBalance >= PROPOSAL_COST_LP, "Insufficient active monthly LP tokens (50 LP required for proposal)");
        monthlyLPBal[msg.sender][currentMonth] = currentBalance - PROPOSAL_COST_LP;

        uint256 proposalId = ++proposalCount;
        Proposal storage p = proposals[proposalId];
        p.id = proposalId;
        p.proposer = msg.sender;
        p.description = description;
        p.requiredBudgetDAI = requiredBudgetDAI;
        p.deadline = block.timestamp + (durationDays * 1 days);
        p.costPaidLP = PROPOSAL_COST_LP;
        emit ProposalCreated(proposalId, msg.sender, description, requiredBudgetDAI, p.deadline, PROPOSAL_COST_LP);
    }

    function vote(uint256 proposalId, bool support) external {
        require(members[msg.sender], "Not a member");
        Proposal storage p = proposals[proposalId];
        require(p.id != 0, "Proposal not found");
        require(block.timestamp < p.deadline, "Proposal voting ended");
        require(!hasVotedOnProposal[proposalId][msg.sender], "Already voted on this proposal");
        uint256 weight = getVotingPower(msg.sender);
        require(weight > 0, "No active voting weight available");
        monthlyLPBal[msg.sender][_getCurrentMonth()] = 0; // full remaining weight consumed 1:1
        hasVotedOnProposal[proposalId][msg.sender] = true;
        if (support) p.forVotes += weight;
        else p.againstVotes += weight;
        emit Voted(proposalId, msg.sender, support, weight);
    }

    // ── Bonding curve unlock (5B DAI) ─────────────────────────────────────────────────────
    function _bondingCurveRaisedDAI() internal view returns (bool ok, uint256 raised) {
        (bool s1, bytes memory d1) = OBS_TOKEN_ADDRESS.staticcall(abi.encodeWithSelector(IBindingCurveToken.totalDaiCollected.selector));
        if (s1 && d1.length >= 32) return (true, abi.decode(d1, (uint256)));
        (bool s2, bytes memory d2) = OBS_TOKEN_ADDRESS.staticcall(abi.encodeWithSelector(IBindingCurveToken.totalRaisedDAI.selector));
        if (s2 && d2.length >= 32) return (true, abi.decode(d2, (uint256)));
        return (false, 0);
    }

    function getBondingCurveRaisedDAI() external view returns (uint256) {
        (, uint256 raised) = _bondingCurveRaisedDAI();
        return raised;
    }

    function checkAndUnlockFunds() external returns (bool) {
        if (fundsUnlocked) return true;
        (bool ok, uint256 raisedDAI) = _bondingCurveRaisedDAI();
        if (!ok) return false;
        if (raisedDAI >= FUNDING_GOAL_DAI) {
            fundsUnlocked = true;
            emit FundsUnlocked(raisedDAI);
            return true;
        }
        return false;
    }

    function isFundsUnlockedView() external view returns (bool) {
        if (fundsUnlocked) return true;
        (bool ok, uint256 raised) = _bondingCurveRaisedDAI();
        return ok && raised >= FUNDING_GOAL_DAI;
    }

    function checkAndUnlockFundsView() external view returns (bool) {
        return this.isFundsUnlockedView();
    }

    /// @dev Informational only: the external WOTS verifier is NOT consulted for fund authorization.
    function obsWotsVerifier() external view returns (address) {
        (bool s, bytes memory d) = OBS_TOKEN_ADDRESS.staticcall(abi.encodeWithSelector(IBindingCurveToken.WOTS_VERIFIER.selector));
        if (!s || d.length < 32) return address(0);
        return abi.decode(d, (address));
    }

    function isVerifierConnectedToOBS() external view returns (bool) {
        return this.obsWotsVerifier() == PQC_WOTS_VERIFIER;
    }

    function creatorDormEntitlement() external pure returns (address creator, uint256 dormsPerFacility, string memory rule) {
        return (CREATOR_WALLET, DORMS_PER_FACILITY, CREATOR_DORM_RULE);
    }

    // ── Robot / PQC setup — updatable until the delayed final revoke ───────────────────────

    /// @notice Link the Roomie robot and its full WOTS public key (2144 bytes). Only its hash is stored.
    function setupRoomieRobotAndLock(address roomieRobotAddress, bytes calldata _pqcPublicKey) external onlyMasterController {
        require(robotConfigUpdatable, "Robot configuration updates permanently locked");
        require(roomieRobotAddress != address(0), "Invalid robot address");
        require(_pqcPublicKey.length == WOTS_PK_LEN, "WOTS public key must be 2144 bytes");
        bytes32 h = keccak256(_pqcPublicKey);
        require(h != bytes32(0), "Invalid PQC public key");

        connectedRoomieRobotAddress = roomieRobotAddress;
        roomiePqcPubkeyHash = h;
        systemPermanentlyLocked = true;
        lastConfigChangeTimestamp = block.timestamp;
        emit RoomieRobotLinkedAndUpdated(msg.sender, roomieRobotAddress, h);
    }

    /// @notice Update the DAO governance WOTS key (full 2144-byte key; only hash stored).
    function updateDaoPqcPublicKey(bytes calldata _newPqcKey) external onlyMasterController {
        require(robotConfigUpdatable, "Configuration permanently locked");
        require(_newPqcKey.length == WOTS_PK_LEN, "WOTS public key must be 2144 bytes");
        daoPqcPubkeyHash = keccak256(_newPqcKey);
        lastConfigChangeTimestamp = block.timestamp;
        emit DaoPqcKeyUpdated(msg.sender, daoPqcPubkeyHash);
    }

    /// @notice Emergency pause for robot disbursements (available while config is still updatable).
    function setDisbursementsPaused(bool paused) external onlyMasterController {
        require(robotConfigUpdatable, "Configuration permanently locked");
        disbursementsPaused = paused;
        emit DisbursementsPausedSet(paused, msg.sender);
    }

    /// @notice Irreversibly fix robot + PQC keys. Requires a 7-day Cool-down after the last change.
    function revokeRobotConfigUpdates() external onlyMasterController {
        require(robotConfigUpdatable, "Already revoked");
        require(connectedRoomieRobotAddress != address(0), "Robot not configured before revoke");
        require(roomiePqcPubkeyHash != bytes32(0), "PQC key not configured before revoke");
        require(block.timestamp >= lastConfigChangeTimestamp + REVOKE_DELAY, "Revoke delay active: 7 days after last config change");
        robotConfigUpdatable = false;
        emit RobotConfigUpdatesRevoked(msg.sender, block.timestamp);
        emit SystemFullyImmutable(msg.sender, block.timestamp);
    }

    function isFullyImmutable() external view returns (bool) {
        return !robotConfigUpdatable && systemPermanentlyLocked;
    }

    function getHardcodedRules() external pure returns (string memory mission, string memory constraints) {
        mission = DAO_MISSION;
        constraints = "Offgrid only: Hindu temples 10000 dorms, Olympic pool, 1h meditation, phones in dorms, ayurveda medical/herbs, vertical-grow buffets 3x/day, solar/battery/AWG/composting toilets, 501(c)(7) 21+ weed-legal states, creator lifetime dorm. ONLY ALLOWED_INGREDIENTS (114) may be grown/held. 60-day cooldown. 5B DAI unlock. 100 LP per 30-day bucket, 50 LP proposal, 1:1 vote. Hybrid WOTS (2144-byte pk) plus secp256k1 ECDSA. 7-day revoke delay; 2-day master rotation.";
    }

    function isAllowedFacilityTag(string calldata tag) external pure returns (bool) {
        return _isAllowedFacility(tag);
    }

    // ── Internal: facility & mission enforcement ──────────────────────────────────────────
    function _isAllowedFacility(string memory tag) internal pure returns (bool) {
        bytes32 h = keccak256(bytes(tag));
        return h == keccak256(bytes("VERTICAL_GROW_INDIA_OFFGRID"))
            || h == keccak256(bytes("BATTERY_STORAGE_OFFGRID"))
            || h == keccak256(bytes("ATMOSPHERIC_WATER_GENERATION"))
            || h == keccak256(bytes("ISKON_DONATION_FACILITY"))
            || h == keccak256(bytes("OFFGRID_VERTICAL_GROW"))
            || h == keccak256(bytes("VERTICAL_GROW_BATTERY_AWG_ISKON"))
            || h == keccak256(bytes("OFFGRID_BATTERY_STORAGE"))
            || h == keccak256(bytes("OFFGRID_AWG_FACILITY"))
            || h == keccak256(bytes("VERTICAL_GROW"))
            || h == keccak256(bytes("BATTERY_STORAGE"))
            || h == keccak256(bytes("ATMOSPHERIC_WATER"))
            || h == keccak256(bytes("ISKON_FACILITY"))
            || h == keccak256(bytes("HINDU_TEMPLE_DORM_OFFGRID"))
            || h == keccak256(bytes("TEMPLE_DORM_HOUSING"))
            || h == keccak256(bytes("HEATED_OLYMPIC_POOL"))
            || h == keccak256(bytes("MEDITATION_HALL_OFFGRID"))
            || h == keccak256(bytes("AYURVEDA_MEDICAL_OFFGRID"))
            || h == keccak256(bytes("AYURVEDA_HERBS"))
            || h == keccak256(bytes("VERTICAL_GROW_BUFFET"))
            || h == keccak256(bytes("COMPOSTING_TOILETS_OFFGRID"))
            || h == keccak256(bytes("SOLAR_BATTERY_AWG_OFFGRID"))
            || h == keccak256(bytes("OFFGRID_TEMPLE_COMPLEX"))
            || h == keccak256(bytes("LANDLINE_PHONE_BOOTH"))
            || h == keccak256(bytes("ONSITE_MEMBER_SMOKING_AREA"));
    }

    function isAllowedIngredient(string calldata ingredient) external pure returns (bool) {
        return _isAllowedIngredient(ingredient);
    }

    function _isAllowedIngredient(string memory ingredient) internal pure returns (bool) {
        if (bytes(ingredient).length == 0) return false;
        string memory packed = string.concat("|", ALLOWED_INGREDIENTS, "|");
        return _contains(packed, string.concat("|", ingredient, "|"));
    }

    function _containsAllowedIngredient(string memory text) internal pure returns (bool) {
        bytes memory packed = bytes(ALLOWED_INGREDIENTS);
        uint256 start;
        for (uint256 i = 0; i <= packed.length; i++) {
            if (i == packed.length || packed[i] == bytes1("|")) {
                uint256 len = i - start;
                if (len > 0) {
                    bytes memory seg = new bytes(len);
                    for (uint256 j = 0; j < len; j++) seg[j] = packed[start + j];
                    if (_contains(text, string(seg))) return true;
                }
                start = i + 1;
            }
        }
        return false;
    }

    function _containsCI(string memory str, string memory substr) internal pure returns (bool) {
        bytes memory s = bytes(str);
        bytes memory p = bytes(substr);
        if (p.length == 0) return true;
        if (p.length > s.length) return false;
        for (uint i = 0; i <= s.length - p.length; i++) {
            bool m = true;
            for (uint j = 0; j < p.length; j++) {
                uint8 a = uint8(s[i + j]);
                uint8 b = uint8(p[j]);
                if (a >= 65 && a <= 90) a += 32;
                if (b >= 65 && b <= 90) b += 32;
                if (a != b) { m = false; break; }
            }
            if (m) return true;
        }
        return false;
    }

    function _proposalAlignsWithMission(string memory description) internal pure returns (bool) {
        if (bytes(description).length < 10) return false;
        return _containsCI(description, "OFFGRID")
            || _containsCI(description, "ISKON")
            || _containsCI(description, "VERTICAL")
            || _containsCI(description, "BATTERY")
            || _containsCI(description, "ATMOSPHERIC")
            || _containsCI(description, "WATER")
            || _containsCI(description, "GROW")
            || _containsCI(description, "DONAT")
            || _containsCI(description, "SOLAR")
            || _containsCI(description, "TEMPLE")
            || _containsCI(description, "DORM")
            || _containsCI(description, "MEDITATION")
            || _containsCI(description, "AYURVEDA")
            || _containsCI(description, "POOL")
            || _containsCI(description, "BUFFET")
            || _containsCI(description, "HINDU")
            || _containsCI(description, "COMPOST")
            || _containsAllowedIngredient(description);
    }

    function _missioLogValid(string calldata log) internal pure returns (bool) {
        if (bytes(log).length < 10) return false;
        return _containsCI(log, "OFFGRID")
            || _containsCI(log, "ISKON")
            || _containsCI(log, "VERTICAL")
            || _containsCI(log, "BATTERY")
            || _containsCI(log, "ATMOSPHERIC")
            || _containsCI(log, "WATER")
            || _containsCI(log, "GROW")
            || _containsCI(log, "SOLAR")
            || _containsCI(log, "DONAT")
            || _containsCI(log, "TEMPLE")
            || _containsCI(log, "DORM")
            || _containsCI(log, "MEDITATION")
            || _containsCI(log, "AYURVEDA")
            || _containsCI(log, "POOL")
            || _containsCI(log, "BUFFET")
            || _containsCI(log, "HINDU")
            || _containsCI(log, "COMPOST")
            || _containsAllowedIngredient(log);
    }

    function _contains(string memory str, string memory substr) internal pure returns (bool) {
        bytes memory s = bytes(str);
        bytes memory p = bytes(substr);
        if (p.length > s.length) return false;
        for (uint i = 0; i <= s.length - p.length; i++) {
            bool matchFound = true;
            for (uint j = 0; j < p.length; j++) {
                if (s[i + j] != p[j]) { matchFound = false; break; }
            }
            if (matchFound) return true;
        }
        return false;
    }

    // ── Real hybrid verification: WOTS (post-quantum) + ECDSA (classical) ─────────────────
    /**
     * @dev `payload` layout: WOTS sig (2144) || current WOTS pk (2144) || next WOTS pk (2144) || ECDSA (65).
     *      Both halves are mandatory: a quantum adversary who breaks ECDSA still cannot forge the WOTS
     *      signature, and an attacker who steals only the WOTS key still cannot sign as the expected signer.
     *      The digest binds the next key, so the key rotation cannot be tampered with by a relayer.
     * @return ok Whether both halves verified.
     * @return nextKeyHash The commitment to install after a successful action (one-time-key guarantee).
     */
    function _verifyHybrid(
        bytes32 messageHash,
        bytes calldata payload,
        address expectedSigner,
        bytes32 expectedPubkeyHash
    ) internal pure returns (bool ok, bytes32 nextKeyHash) {
        if (payload.length != HYBRID_PAYLOAD_LEN) return (false, bytes32(0));
        if (messageHash == bytes32(0)) return (false, bytes32(0));
        if (expectedSigner == address(0)) return (false, bytes32(0));
        if (expectedPubkeyHash == bytes32(0)) return (false, bytes32(0));

        bytes calldata wotsSig = payload[0:WOTS_PK_LEN];
        bytes calldata wotsPk = payload[WOTS_PK_LEN:2 * WOTS_PK_LEN];
        bytes calldata nextPk = payload[2 * WOTS_PK_LEN:3 * WOTS_PK_LEN];
        bytes calldata ecdsa = payload[3 * WOTS_PK_LEN:HYBRID_PAYLOAD_LEN];

        if (keccak256(wotsPk) != expectedPubkeyHash) return (false, bytes32(0));
        nextKeyHash = keccak256(nextPk);
        if (nextKeyHash == bytes32(0)) return (false, bytes32(0));

        bytes32 digest = keccak256(abi.encodePacked(messageHash, nextKeyHash));
        if (!Wots.verify(digest, wotsSig, wotsPk)) return (false, bytes32(0));

        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(ecdsa.offset)
            s := calldataload(add(ecdsa.offset, 0x20))
            v := byte(0, calldataload(add(ecdsa.offset, 0x40)))
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return (false, bytes32(0));
        if (r == bytes32(0) || s == bytes32(0)) return (false, bytes32(0));

        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address recovered = ecrecover(ethSignedHash, v, r, s);
        if (recovered == address(0)) recovered = ecrecover(digest, v, r, s);
        if (recovered != expectedSigner) return (false, bytes32(0));
        return (true, nextKeyHash);
    }

    /// @notice Authenticated DAO attestation. Records a nonce-bound action hash (no treasury control).
    function executePqcSecuredDaoAction(bytes calldata actionData, uint256 providedNonce, bytes calldata pqcSignature) external {
        require(!disbursementsPaused, "Disbursements paused");
        require(providedNonce == daoGovernanceNonce, "Invalid DAO nonce");
        bytes32 messageHash = keccak256(abi.encodePacked(actionData, providedNonce));
        (bool ok, bytes32 nextKeyHash) = _verifyHybrid(messageHash, pqcSignature, masterController, daoPqcPubkeyHash);
        require(ok, "DAO PQC Failure: hybrid WOTS+ECDSA invalid or signer not master");
        daoPqcPubkeyHash = nextKeyHash; // rotate after every use — WOTS keys are one-time
        daoGovernanceNonce++;
        emit DAOActionExecutedWithPQC(providedNonce, messageHash);
    }

    /**
     * @notice Robot-driven disbursement: 5B DAI unlock, 60-day cooldown, real hybrid WOTS+ECDSA,
     *         proposal linkage, facility allowlist and mission log enforcement.
     */
    function executeIskonDisbursementWithPQC(
        address recipient,
        uint256 amount,
        string calldata facilityTag,
        uint256 providedNonce,
        string calldata missionLog,
        bytes calldata pqcSignature,
        uint256 linkedProposalId
    ) external {
        require(fundsUnlocked, "Treasury vault funds not unlocked via 5B DAI bonding curve");
        require(systemPermanentlyLocked, "System not locked with robot credentials");
        require(!disbursementsPaused, "Disbursements paused");
        require(block.timestamp >= lastFundReleaseTimestamp + SPENDING_COOLDOWN, "Robot timeout active: Funds can only be released 1 time every 2 months");
        require(providedNonce == robotExecutionNonce, "Invalid execution nonce");
        require(recipient != address(0), "Invalid recipient");
        require(amount > 0, "Invalid amount");
        require(_isAllowedFacility(facilityTag), "Facility not in hardcoded off-grid ISKON allowlist");
        require(_missioLogValid(missionLog), "MissionLog must reference hardcoded mission (offgrid/ISKON/vertical/battery/AWG)");
        require(obsVaultToken.balanceOf(address(this)) >= amount, "Insufficient vault OBS balance");

        require(linkedProposalId != 0, "Disbursement must link to approved proposal");
        require(linkedProposalId <= proposalCount, "Invalid linked proposal");
        Proposal storage prop = proposals[linkedProposalId];
        require(prop.id != 0, "Proposal not found");
        require(block.timestamp >= prop.deadline, "Proposal voting not ended");
        require(prop.forVotes > prop.againstVotes, "Proposal not approved by weighted vote");
        require(!prop.executed, "Proposal already executed/disbursed");
        require(amount <= prop.requiredBudgetDAI, "Amount exceeds proposal budget");
        prop.executed = true;

        bytes32 messageHash = keccak256(abi.encodePacked(msg.sender, recipient, amount, facilityTag, providedNonce, missionLog, linkedProposalId));
        (bool ok, bytes32 nextKeyHash) = _verifyHybrid(messageHash, pqcSignature, connectedRoomieRobotAddress, roomiePqcPubkeyHash);
        require(ok, "Robot PQC Failure: hybrid WOTS+ECDSA invalid, nonce mismatch, or wrong key");
        roomiePqcPubkeyHash = nextKeyHash; // rotate after every disbursement — WOTS keys are one-time

        robotExecutionNonce++;
        lastFundReleaseTimestamp = block.timestamp;
        require(obsVaultToken.transfer(recipient, amount), "Vault token transfer failed");

        uint256 disbursementId = ++disbursementCount;
        disbursements[disbursementId] = DisbursementLog({
            disbursementId: disbursementId,
            recipient: recipient,
            amountDAI: amount,
            facilityTag: facilityTag,
            timestamp: block.timestamp,
            fullyOffGridSolarPowered: true,
            linkedProposalId: linkedProposalId,
            missionLog: missionLog
        });
        totalFundsDisbursedDAI += amount;
        emit FundsDisbursedByRobot(recipient, amount, facilityTag, missionLog, providedNonce);
    }

    // ── Views ─────────────────────────────────────────────────────────────────────────────
    function getMemberCount() external view returns (uint256) { return memberList.length; }
    function getProposal(uint256 id) external view returns (Proposal memory) { return proposals[id]; }
    function getDisbursement(uint256 id) external view returns (DisbursementLog memory) { return disbursements[id]; }
    function getCurrentMonth() external view returns (uint256) { return _getCurrentMonth(); }
    function getWotsParams() external pure returns (uint256 len, uint256 pkBytes, uint256 hybridBytes) {
        return (67, WOTS_PK_LEN, HYBRID_PAYLOAD_LEN);
    }
    function getTimeUntilNextDisbursement() external view returns (uint256) {
        if (block.timestamp >= lastFundReleaseTimestamp + SPENDING_COOLDOWN) return 0;
        return (lastFundReleaseTimestamp + SPENDING_COOLDOWN) - block.timestamp;
    }
}
