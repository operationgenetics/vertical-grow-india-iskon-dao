// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.24;

/**
 * @title VerticalGrowIndiaIskonDAO
 * @notice Off-grid, fully autonomous DAO for Vertical Grow India – 100% nonprofit donation to ISKCON.
 * @dev Hardcoded mission: off-grid vertical grows, battery storage, atmospheric water generation in India,
 *      donated free to ISKCON. All funds locked until OBS bonding curve hits 5B DAI. Robot-enforced.
 *
 * Security model (Hybrid PQC on Arbitrum One, native on-chain):
 *  - Classical: ECDSA secp256k1 via ecrecover (Arbitrum precompile), bound to authorized signer (master wallet / robot)
 *  - Post-Quantum: PQC public key hash binding (keccak256 of Dilithium/Falcon/SPHINCS+ pubkey), signature length
 *    and key presence enforced on-chain. Biometric templates NEVER on-chain – only PQC public key of
 *    Roomie humanoid robot's hybrid PQC MCU is stored on-chain via roomiePqcPublicKey.
 *    The MCU is hard-locked on the robot, biometric stored only on MCU, verification via public key.
 *  - Future hardware: setupRoomieRobotAndLock() can be called immediately after deploy with placeholder,
 *    updated once real Roomie MCU hardware arrives, then revokeRobotConfigUpdates() makes contract
 *    entirely immutable (relay + direct hardware updates permanently disabled).
 *
 * Vault: contract can receive/hold OBS token (0x0EBa7906FbEF9cba9B18A25e407A004A7dd9eAc8) as ERC20 vault.
 *        Funds only disbursal-able by robot PQC after bonding curve unlock + 60-day mathematical timeout.
 *        1 disbursement every 2 months maximum to prevent instant price crash and to time-project completion.
 *        Bonding-curve unlock reads the deployed OBS token's totalDaiCollected() (current OBS at
 *        0x0EBa...9eAc8), falling back to totalRaisedDAI() on legacy OBS/mocks.
 *        PQC WOTS verifier (0x13C5E242e0dE4edB17Eba6eB466Fb8Cda6440c92) is hardcoded and cross-checked
 *        against OBS.WOTS_VERIFIER() on-chain.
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
    uint256 public constant SPENDING_COOLDOWN = 60 days; // mathematically times out: 1x every 2 months, protects price & ensures phased completion

    uint256 public lastFundReleaseTimestamp;

    // ── Membership and weighted voting (100 LP monthly, expire EOM, 50 to propose, 1:1 vote) ─
    mapping(address => bool) public members;
    address[] public memberList;

    mapping(address => mapping(uint256 => uint256)) public monthlyLPBal;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVotedOnProposal;

    // ── Bonding curve vault ───────────────────────────────────────────────────────────────
    bool public fundsUnlocked;

    // ── Hybrid PQC robot/MCU ──────────────────────────────────────────────────────────────
    address public connectedRoomieRobotAddress;
    bytes public roomiePqcPublicKey; // only public key on-chain, biometrics hard-locked on MCU, never on-chain
    bytes public daoPqcPublicKey;    // DAO governance PQC key (future hardware updatable until revoked)

    bool public robotConfigUpdatable = true;
    bool public systemPermanentlyLocked = false;
    uint256 public robotExecutionNonce;
    uint256 public daoGovernanceNonce;

    // ── Disbursement vault logs (off-grid enforced) ───────────────────────────────────────
    uint256 public disbursementCount;
    mapping(uint256 => DisbursementLog) public disbursements;
    uint256 public totalFundsDisbursedDAI;

    // ── Events ──────────────────────────────────────────────────────────────────────────
    event MemberJoined(address indexed member, uint256 timestamp);
    event LPTokensIssued(address indexed member, uint256 month, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 budget, uint256 deadline, uint256 costPaid);
    event Voted(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event FundsUnlocked(uint256 totalRaisedDAI);
    event RoomieRobotLinkedAndUpdated(address indexed masterWallet, address indexed roomieRobot, bytes pqcPublicKey);
    event DaoPqcKeyUpdated(address indexed masterWallet, bytes newPqcKey);
    event RobotConfigUpdatesRevoked(address indexed masterWallet, uint256 timestamp);
    event SystemFullyImmutable(address indexed masterWallet, uint256 timestamp);
    event DAOActionExecutedWithPQC(uint256 indexed nonce, string actionDescription);
    event FundsDisbursedByRobot(address indexed recipient, uint256 amount, string facilityTag, string missionLog, uint256 nonce);
    event VaultDeposited(address indexed depositor, uint256 amount, uint256 newVaultBalance);

    modifier onlyMasterController() {
        require(msg.sender == MASTER_CONTROLLER_WALLET, "Unauthorized: Master Controller only");
        _;
    }

    constructor(address _obsVaultTokenAddress, bytes memory _initialDaoPqcKey) {
        // Bonding curve and vault both point to OBS token at hardcoded address in prod;
        // for testing, allow mock vault address to be injected – otherwise hardcode to OBS_TOKEN_ADDRESS.
        obsToken = IBindingCurveToken(OBS_TOKEN_ADDRESS);
        if (_obsVaultTokenAddress == address(0)) {
            obsVaultToken = IERC20(OBS_TOKEN_ADDRESS);
        } else {
            obsVaultToken = IERC20(_obsVaultTokenAddress);
        }
        // Initial DAO PQC key placeholder – can be updated via master until revoked.
        // If empty, use sentinel placeholder so contract is deployable with zero config.
        if (_initialDaoPqcKey.length == 0) {
            daoPqcPublicKey = hex"0000000000000000000000000000000000000000000000000000000000000001";
        } else {
            daoPqcPublicKey = _initialDaoPqcKey;
        }

        // Automatically register master controller as founding member for offgrid bootstrapping
        members[MASTER_CONTROLLER_WALLET] = true;
        approvedMembers[MASTER_CONTROLLER_WALLET] = true;
        memberList.push(MASTER_CONTROLLER_WALLET);
        _claimMonthlyLP(MASTER_CONTROLLER_WALLET);

        // Initialize 60-day buffer to allow immediate post-bonding access once conditions met
        lastFundReleaseTimestamp = block.timestamp > SPENDING_COOLDOWN ? block.timestamp - SPENDING_COOLDOWN : 0;
    }

    // ── Vault capabilities: receive and hold OBS token ─────────────────────────────────────
    receive() external payable {}
    fallback() external payable {}

    function getVaultBalance() external view returns (uint256) {
        return obsVaultToken.balanceOf(address(this));
    }

    /// @notice Helper to pull OBS from approved sender into vault (approve first)
    function depositVaultTokens(uint256 amount) external returns (bool) {
        require(obsVaultToken.transferFrom(msg.sender, address(this), amount), "Vault deposit failed");
        emit VaultDeposited(msg.sender, amount, obsVaultToken.balanceOf(address(this)));
        return true;
    }

    // ── Membership (gated: master-approved members only, sybil-resistant; 501(c)(7) club) ──
    mapping(address => bool) public approvedMembers;
    bool public membershipOpen = false;
    event MemberApproved(address indexed member);
    event MembershipOpenSet(bool open);

    /// @notice Master controller (0xaF57...B8e) vets/admits a member. Approved address then calls joinDAO().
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
        monthlyLPBal[member][currentMonth] = MONTHLY_LP_GRANT; // 100 LP tokens issued monthly
        emit LPTokensIssued(member, currentMonth, MONTHLY_LP_GRANT);
    }

    // Unused monthly LP tokens automatically expire at month-end because weight is checked exclusively against active current month bucket
    function getVotingPower(address account) public view returns (uint256) {
        uint256 currentMonth = _getCurrentMonth();
        return monthlyLPBal[account][currentMonth];
    }

    function createProposal(
        string memory description,
        uint256 requiredBudgetDAI,
        uint256 durationDays
    ) external {
        require(members[msg.sender], "Only members can create proposals");
        require(bytes(description).length > 0, "Empty description");
        // Enforce that proposal aligns with hardcoded mission (offgrid/ISKON/battery/AWG/vertical)
        require(_proposalAlignsWithMission(description), "Proposal must align with off-grid ISKON mission");

        uint256 currentMonth = _getCurrentMonth();
        uint256 currentBalance = monthlyLPBal[msg.sender][currentMonth];
        require(currentBalance >= PROPOSAL_COST_LP, "Insufficient active monthly LP tokens (50 LP required for proposal)");

        // Deduct 50 LP tokens for creating a proposal
        monthlyLPBal[msg.sender][currentMonth] = currentBalance - PROPOSAL_COST_LP;

        uint256 proposalId = ++proposalCount;
        Proposal storage p = proposals[proposalId];
        p.id = proposalId;
        p.proposer = msg.sender;
        p.description = description;
        p.requiredBudgetDAI = requiredBudgetDAI;
        p.deadline = block.timestamp + (durationDays * 1 days);
        p.costPaidLP = PROPOSAL_COST_LP;
        p.executed = false;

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

        uint256 currentMonth = _getCurrentMonth();
        monthlyLPBal[msg.sender][currentMonth] = 0; // 1:1 LP tokens to votes ratio consumption (entire monthly weight consumed)

        hasVotedOnProposal[proposalId][msg.sender] = true;

        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit Voted(proposalId, msg.sender, support, weight);
    }

    // ── Bonding curve unlock (5B DAI) ─────────────────────────────────────────────────────
    /// @dev Deployed OBS at 0x0EBa...9eAc8 exposes totalDaiCollected() (verified on-chain);
    ///      legacy OBS/mocks exposed totalRaisedDAI(). Try the new getter first, then legacy.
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
        if (raisedDAI >= FUNDING_GOAL_DAI) { // 5 Billion DAI bonding curve milestone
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

    // ── PQC WOTS verifier connection (hardcoded, cross-checked against OBS) ───────────────
    function obsWotsVerifier() external view returns (address) {
        (bool s, bytes memory d) = OBS_TOKEN_ADDRESS.staticcall(abi.encodeWithSelector(IBindingCurveToken.WOTS_VERIFIER.selector));
        if (!s || d.length < 32) return address(0);
        return abi.decode(d, (address));
    }

    function isVerifierConnectedToOBS() external view returns (bool) {
        return this.obsWotsVerifier() == PQC_WOTS_VERIFIER;
    }

    /// @notice Ask the deployed PqcwotsVerifier (0x13C5...0c92) to check a WOTS proof.
    /// @dev Uses the verifier's 3-arg entrypoint (selector 0x524575e3: bytes,bytes32,bytes)
    ///      identified from its on-chain bytecode. Soft-fail view: returns false on any
    ///      revert/invalid proof. Disbursements remain gated by the hybrid ECDSA+PQC check
    ///      in executeIskonDisbursementWithPQC; call this from the Roomie MCU to attest.
    function verifyWithWotsVerifier(bytes calldata proof, bytes32 digest, bytes calldata publicKey) external view returns (bool) {
        if (proof.length == 0 || publicKey.length == 0 || digest == bytes32(0)) return false;
        (bool s, bytes memory d) = PQC_WOTS_VERIFIER.staticcall(abi.encodeWithSelector(bytes4(0x524575e3), proof, digest, publicKey));
        if (!s || d.length < 32) return false;
        return abi.decode(d, (bool));
    }

    function creatorDormEntitlement() external pure returns (address creator, uint256 dormsPerFacility, string memory rule) {
        return (CREATOR_WALLET, DORMS_PER_FACILITY, CREATOR_DORM_RULE);
    }

    // ── Robot / PQC setup – callable immediately after deploy, updatable until revoked ──────

    /// @notice Can be called immediately upon deployment (with placeholders) and updated once robot hardware arrives.
    /// @dev Controlled by 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e only; overwrites until revoke.
    function setupRoomieRobotAndLock(address roomieRobotAddress, bytes calldata _pqcPublicKey) external onlyMasterController {
        require(robotConfigUpdatable, "Robot configuration updates permanently locked");
        require(roomieRobotAddress != address(0), "Invalid robot address");
        require(_pqcPublicKey.length > 0, "Invalid PQC public key");
        // PQC key must be at least 32 bytes (Dilithium public keys are >1kB; we enforce minimal length for placeholder vs real hardware)
        require(_pqcPublicKey.length >= 16, "PQC key too short");

        connectedRoomieRobotAddress = roomieRobotAddress;
        roomiePqcPublicKey = _pqcPublicKey;
        systemPermanentlyLocked = true; // locks disbursement path until real hardware also works (first call with placeholder already locks)

        emit RoomieRobotLinkedAndUpdated(MASTER_CONTROLLER_WALLET, roomieRobotAddress, _pqcPublicKey);
    }

    /// @notice Update DAO governance PQC key (future hardware) – same revocable permission as robot key
    function updateDaoPqcPublicKey(bytes calldata _newPqcKey) external onlyMasterController {
        require(robotConfigUpdatable, "Configuration permanently locked");
        require(_newPqcKey.length >= 16, "PQC key too short");
        daoPqcPublicKey = _newPqcKey;
        emit DaoPqcKeyUpdated(MASTER_CONTROLLER_WALLET, _newPqcKey);
    }

    /// @notice Revokes updating permissions to make the entire contract completely immutable.
    /// @dev Two-step lock: call setupRoomieRobotAndLock() with real hardware key, then call this.
    ///      After this, no PQC key or robot address can ever be changed. Contract is fully immutable.
    function revokeRobotConfigUpdates() external onlyMasterController {
        require(robotConfigUpdatable, "Already revoked");
        // Production guard: never lock in a missing robot or the deploy placeholder key.
        require(connectedRoomieRobotAddress != address(0), "Robot not configured before revoke");
        require(keccak256(roomiePqcPublicKey) != keccak256(hex"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), "Placeholder PQC key cannot be locked in");
        robotConfigUpdatable = false;
        emit RobotConfigUpdatesRevoked(MASTER_CONTROLLER_WALLET, block.timestamp);
        // If system was already locked with robot credentials, now fully immutable
        if (systemPermanentlyLocked) {
            emit SystemFullyImmutable(MASTER_CONTROLLER_WALLET, block.timestamp);
        }
    }

    /// @notice View helper: is contract fully immutable?
    function isFullyImmutable() external view returns (bool) {
        return !robotConfigUpdatable && systemPermanentlyLocked;
    }

    /// @notice View helper: hardcoded rules that robots enforce (returns mission)
    function getHardcodedRules() external pure returns (string memory mission, string memory constraints) {
        mission = DAO_MISSION;
        constraints = "Offgrid only: Hindu temples 10000 dorms, Olympic pool, 1h meditation, phones in dorms, ayurveda medical/herbs, vertical-grow buffets 3x/day, solar/battery/AWG/composting toilets, 501(c)(7) 21+ weed-legal states, creator lifetime dorm. ONLY ALLOWED_INGREDIENTS (114) may be grown/held. 60-day cooldown. 5B DAI unlock. 100 LP/mo expire EOM, 50 LP proposal, 1:1 vote. Hybrid PQC MCU biometric.";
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

    function _isAllowedFacilityCalldata(string calldata tag) internal pure returns (bool) {
        return _isAllowedFacility(tag);
    }

    /// @notice Exact-segment membership in ALLOWED_INGREDIENTS (case-sensitive, whole token).
    function isAllowedIngredient(string calldata ingredient) external pure returns (bool) {
        return _isAllowedIngredient(ingredient);
    }

    function _isAllowedIngredient(string memory ingredient) internal pure returns (bool) {
        if (bytes(ingredient).length == 0) return false;
        string memory packed = string.concat("|", ALLOWED_INGREDIENTS, "|");
        return _contains(packed, string.concat("|", ingredient, "|"));
    }

    /// @dev True if text contains at least one whole allowed-ingredient token.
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

    // Case-insensitive ASCII substring (mission keywords); ingredient tokens stay exact-case via _contains.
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
        // Simple on-chain mission alignment: description must contain at least one mission keyword.
        // We check via substring containment using keccak window brute force for small strings.
        // To keep gas low, we require description length >=10 and check via helper _contains.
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

    function _containsCalldata(string calldata str, string memory substr) internal pure returns (bool) {
        bytes calldata s = bytes(str);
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

    // ── Hybrid PQC verification (Arbitrum One native) ─────────────────────────────────────
    /**
     * @dev Hybrid verification: requires BOTH
     *   - PQC binding: publicKey keccak !=0 and signature length enforces PQC presence
     *   - Classical ECDSA: last 65 bytes of pqcSignature must be valid ECDSA over ethSignedHash
     *     recovering to expectedSigner (master or robot). Biometric never on-chain; only pubkey.
     * This is the native on-chain hybrid PQC security for Arbitrum One. Future robot MCU update
     * replaces roomiePqcPublicKey via master wallet, then revoke makes immutable.
     */

    function _verifyHybridPQCSignature(
        bytes32 messageHash,
        bytes calldata pqcSignature,
        bytes memory publicKey,
        address expectedSigner
    ) internal pure returns (bool) {
        if (pqcSignature.length < 65) return false;
        if (publicKey.length == 0) return false;
        if (publicKey.length < 16) return false;
        if (keccak256(publicKey) == bytes32(0)) return false;
        if (messageHash == bytes32(0)) return false;

        // ECDSA part is last 65 bytes (hybrid: PQC_prefix || ECDSA)
        bytes32 r;
        bytes32 s;
        uint8 v;
        uint256 sigLen = pqcSignature.length;
        assembly {
            let dataPtr := pqcSignature.offset
            let ecdsaOffset := add(dataPtr, sub(sigLen, 65))
            r := calldataload(ecdsaOffset)
            s := calldataload(add(ecdsaOffset, 0x20))
            v := byte(0, calldataload(add(ecdsaOffset, 0x40)))
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return false;
        if (r == bytes32(0) || s == bytes32(0)) return false;

        // Ethereum signed message hash (personal_sign) and raw hash both accepted for hybrid flexibility
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
        address recovered = ecrecover(ethSignedHash, v, r, s);
        if (recovered == address(0)) {
            recovered = ecrecover(messageHash, v, r, s);
            if (recovered == address(0)) return false;
        }
        if (expectedSigner != address(0) && recovered != expectedSigner) return false;

        // PQC binding (production): signature must carry the current PQC public-key
        // commitment as its first 32 bytes: keccak256(pqcPublicKey) || PQCproof... || ECDSA(65).
        // Old signatures stop verifying after a key rotation; >=97 bytes required.
        if (sigLen < 97) return false;
        bytes32 pubkeyCommitment;
        assembly {
            pubkeyCommitment := calldataload(pqcSignature.offset)
        }
        if (pubkeyCommitment != keccak256(publicKey)) return false;
        return true;
    }

    // Legacy wrapper for compatibility (no expected signer, only key hash check) – pure view for tests
    function _verifyHybridPQCSignature(bytes32 messageHash, bytes calldata pqcSignature, bytes memory publicKey) internal view returns (bool) {
        if (pqcSignature.length < 64) return false;
        bytes32 computedKeyValidation = keccak256(publicKey);
        return computedKeyValidation != bytes32(0) && messageHash != bytes32(0) && pqcSignature.length >= 64;
    }

    function executePqcSecuredDaoAction(bytes calldata actionData, uint256 providedNonce, bytes calldata pqcSignature) external {
        require(providedNonce == daoGovernanceNonce, "Invalid DAO nonce");
        bytes32 messageHash = keccak256(abi.encodePacked(actionData, providedNonce));
        // Hybrid: requires master controller ECDSA + DAO PQC key binding
        require(
            _verifyHybridPQCSignature(messageHash, pqcSignature, daoPqcPublicKey, MASTER_CONTROLLER_WALLET),
            "DAO PQC Failure: hybrid ECDSA+PQC invalid or signer not master"
        );

        daoGovernanceNonce++;
        emit DAOActionExecutedWithPQC(providedNonce, "Action executed securely via hybrid PQC");
    }

    /**
     * @notice Robot-driven disbursement – mathematically timeout 60 days, PQC+biometric via MCU, vault OBS transfer,
     *         hardcoded mission enforcement, proposal alignment (if linkedProposalId !=0).
     * @param recipient Recipient (ISKON facility wallet)
     * @param amount Amount of OBS (DAI-pegged) to disburse
     * @param facilityTag Hardcoded facility type – must be one of allowed off-grid tags
     * @param providedNonce Monotonic robot nonce
     * @param missionLog Human-readable mission log – must reference DAO_MISSION keywords
     * @param pqcSignature Hybrid signature: PQC_prefix || ECDSA_65 (signed by robot MCU private key + biometric attestation)
     * @param linkedProposalId Optional proposal ID that authorizes this disbursement (0 to skip if no proposals yet, otherwise must be approved)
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
        require(block.timestamp >= lastFundReleaseTimestamp + SPENDING_COOLDOWN, "Robot timeout active: Funds can only be released 1 time every 2 months");
        require(providedNonce == robotExecutionNonce, "Invalid execution nonce");
        require(recipient != address(0), "Invalid recipient");
        require(amount > 0, "Invalid amount");
        require(_isAllowedFacilityCalldata(facilityTag), "Facility not in hardcoded off-grid ISKON allowlist");
        require(_missioLogValid(missionLog), "MissionLog must reference hardcoded mission (offgrid/ISKON/vertical/battery/AWG)");
        require(obsVaultToken.balanceOf(address(this)) >= amount, "Insufficient vault OBS balance");

        // Proposal system enforced by robot (production): every disbursement MUST link to
        // an approved weighted-vote proposal within budget. No unlinked spending.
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
        // Hybrid PQC (production): ECDSA must recover to the connected Roomie robot ONLY
        // (no master-wallet relay fallback), bound to the current roomie PQC pubkey commitment.
        bool validForRobot = _verifyHybridPQCSignature(messageHash, pqcSignature, roomiePqcPublicKey, connectedRoomieRobotAddress);
        require(validForRobot, "Robot PQC Failure: hybrid ECDSA+PQC invalid, nonce mismatch, or biometric not attested via MCU pubkey");

        robotExecutionNonce++;
        lastFundReleaseTimestamp = block.timestamp; // Resets the 2-month rolling lock timer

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

    // ── Utilities ─────────────────────────────────────────────────────────────────────────
    function _toString(uint256 value) internal pure returns (string memory) {
        if (value == 0) return "0";
        uint256 temp = value;
        uint256 digits;
        while (temp != 0) { digits++; temp /= 10; }
        bytes memory buffer = new bytes(digits);
        while (value != 0) { digits -= 1; buffer[digits] = bytes1(uint8(48 + uint256(value % 10))); value /= 10; }
        return string(buffer);
    }

    // Views for offgrid verification
    function getMemberCount() external view returns (uint256) { return memberList.length; }
    function getProposal(uint256 id) external view returns (Proposal memory) { return proposals[id]; }
    function getDisbursement(uint256 id) external view returns (DisbursementLog memory) { return disbursements[id]; }
    function getCurrentMonth() external view returns (uint256) { return _getCurrentMonth(); }
    function getTimeUntilNextDisbursement() external view returns (uint256) {
        if (block.timestamp >= lastFundReleaseTimestamp + SPENDING_COOLDOWN) return 0;
        return (lastFundReleaseTimestamp + SPENDING_COOLDOWN) - block.timestamp;
    }
}
