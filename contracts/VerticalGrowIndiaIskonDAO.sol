// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./ObscuraPQC.sol";

/**
 * @title VerticalGrowIndiaIskonDAO
 * @notice ISKCON DAO contract (Arbitrum One) - spec-compliant.
 *
 * Spec:
 * - OBS token: 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A
 * - PQC verifier: 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588
 * - Robot admin: 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e (setup/update only)
 * - 100 LP monthly to every member (no admin). LP expires end of epoch if not used.
 * - 50 LP to create proposal. 1 LP = 1 vote.
 * - Bonding curve unlock at 5,000,000,000 DAI (REAL OBS curve read). Vault holds OBS.
 * - Hybrid PQC: robot actions require msg.sender == roomieRobot + PQC proof.
 * - setupRoomieRobotAndLock callable immediately after deploy by ROBOT_ADMIN.
 * - update revocable; revokeAndUpdatePermissions() makes contract immutable.
 * - Robot spend: 1 authorization per 60 days, budget/tranche cap, project completion tracking.
 */
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract VerticalGrowIndiaIskonDAO {
    // --- Spec constants ---
    address public constant OBS_TOKEN = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address public constant PQC_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address public constant ROBOT_ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address public constant PQC_SETUP_CONTROLLER = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e; // legacy alias

    uint256 public constant BONDING_CURVE_THRESHOLD_DAI = 5_000_000_000 * 1e18;
    uint256 public constant LP_MONTHLY_AMOUNT = 100 * 1e18;
    uint256 public constant PROPOSAL_COST_LP = 50 * 1e18;
    uint256 public constant EPOCH_SECONDS = 30 days;
    uint256 public constant BIMONTHLY_INTERVAL = 60 days;
    uint256 public constant MIN_TRANCHE_INTERVAL = 60 days;
    uint256 public constant MAX_BIMONTHLY_BPS = 1000;
    uint256 public constant MAX_MILESTONES = 24;

    // --- Hardcoded off-grid + water + approved asset manifest (spec) ---
    string public constant OFFGRID_WATER_SYSTEM = "Offgrid Vertical farm alkaline water atmospheric generation / Watergen / carbonation and alkalizer";
    string public constant APPROVED_ASSETS_MANIFEST = "Jackfruit, Sweet potatoes, Cutie oranges, Rice, Kale, Spinach, Avacados, Kiwis, Limes, Lemons, Pineapple, Ashwaganda, Lionsmane, Portobello, Shiitake mushroom, Egg laying hens, Irish moss /chondrus crispus, Wheat, Watermelon, Banana, Cantaloupe, Mango, Watergen / carbonation and alkalizer, Monk fruit, Almonds /equiment to make almond milk, Cherrys, Mandarins, Coconut, Pumpkin, Monk fruit, Cinnamon, Ginger, Nutmeg, Cloves, Vanilla planifolia, Goats, Sheep, Potato's, Tomatoes, Wheat, Cocao, Red seaweed, Chickpeas, Apples, Grapes, Onion, Garlic, Capsicum annuum plant, Pepper, Cucumbers, Parsley, Chives, Molasses, Nannochloropsis oceanica, Spirulina (Cyanobacteria), Ginger, Long pepper (Pippali), Black pepper, Haritaki, Bibhitaki, Amla, Cumin, Fennel, Coriander, Ajwain (carom seed), Mustard seed, Rock salt (used medicinally), Neem, Turmeric, Guduchi, Manjistha, Kutki, Aloe vera, Triphala (formula), Giloy (same as Guduchi), Daruharidra (tree turmeric), Sariva (Indian sarsaparilla), Ashwagandha, Brahmi, Shankhpushpi, Vacha (calamus), Jatamansi, Tagara (valerian type), Tulsi, Mandukaparni (Gotu kola), Shatavari, Ghee-based herbal preparations, Bala (Sida cordifolia), Vidari kand, Licorice, Vasaka (Adhatoda), Haridra (turmeric), Kantakari, Bharangi, Nirgundi, Shallaki (Boswellia), Guggulu, Eranda (castor plant), Dashmoola group (10-root formula), Ashoka tree bark, Lodhra, Kumari (aloe vera), Dashmoola components, Sandalwood, Khadira (acacia), Haridra, Arjuna bark, Punarnava, Bhringraj, Amalaki (Amla), Gokshura, Shyonaka, Patala, Agnimantha, Gambhari";

    // --- Robot / PQC state ---
    address public robotAdmin;
    address public roomieRobot;
    bytes32 public daoPqcPublicKey;      // hash of public key (public key only; biometrics on MCU)
    bytes public roomiePqcKey;            // raw public key bytes
    bool public configUpdatesRevoked;     // immutable flag
    bool public isImmutable;
    bool public robotConfigured;
    uint256 public robotNonce;

    // --- Membership / LP ---
    mapping(address => bool) public isMember;
    mapping(address => bool) public memberStatus; // alias
    uint256 public memberCount;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;
    mapping(address => mapping(uint256 => uint256)) public monthlyLpBalance;

    // --- Vault ---
    uint256 public obsVaultBalance; // accounting mirror; actual balance checked via OBS_TOKEN
    uint256 public lastAuthorizationTime;
    uint256 public periodSpent;
    uint256 public periodStart;

    // --- Proposals / projects ---
    struct Proposal {
        address proposer;
        address payee;
        string description;
        uint256 budgetOBS;
        uint8 milestones;
        uint256 epoch;
        uint256 deadline;
        uint256 yesVotes;
        uint256 noVotes;
        bool finalized;
        bool passed;
        bool executed;
    }
    struct Project {
        uint256 proposalId;
        address payee;
        uint256 budgetOBS;
        uint256 released;
        uint8 milestones;
        uint8 milestonesDone;
        uint64 lastTrancheAt;
        bool completed;
    }

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;
    uint256 public projectCount;
    mapping(uint256 => Project) public projects;
    mapping(uint256 => bool) public proposalActivated;

    // --- Events ---
    event RoomieRobotSetUp(address indexed robot, bytes32 indexed pkHash);
    event DaoPqcKeyUpdated(bytes32 indexed oldKey, bytes32 indexed newKey);
    event ConfigUpdatesRevoked();
    event PermissionsRevoked(address indexed admin);
    event MemberJoined(address indexed member, uint256 timestamp);
    event MonthlyLPIssued(address indexed member, uint256 indexed epoch, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 deadline);
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event ProposalFinalized(uint256 indexed proposalId, bool passed, uint256 yesVotes, uint256 noVotes);
    event ProjectActivated(uint256 indexed projectId, uint256 indexed proposalId, address payee, uint256 budgetOBS, uint8 milestones);
    event MilestoneReleased(uint256 indexed projectId, uint8 milestone, uint256 amount, string evidence);
    event ProjectCompleted(uint256 indexed projectId, uint256 totalReleased);
    event VaultDeposit(address indexed token, address indexed from, uint256 amount);
    event RobotSpendAuthorized(address indexed robot, address indexed to, uint256 amount, string milestone, uint256 when);

    constructor() {
        robotAdmin = ROBOT_ADMIN;
        configUpdatesRevoked = false;
        isImmutable = false;
    }

    modifier onlyRobotAdmin() {
        require(msg.sender == robotAdmin || msg.sender == ROBOT_ADMIN, "Unauthorized: Robot admin only");
        _;
    }

    modifier whenConfigActive() {
        require(!configUpdatesRevoked && !isImmutable, "Config updates already revoked");
        _;
    }

    function getCurrentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_SECONDS;
    }

    // --- Real bonding curve read (OBS token) ---
    function bondingCurveRaised() public view returns (uint256 raised) {
        (bool ok, bytes memory ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("totalDaiCollected()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        (ok, ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("daiReserve()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        return raised;
    }

    function fundsUnlocked() public view returns (bool) {
        return bondingCurveRaised() >= BONDING_CURVE_THRESHOLD_DAI;
    }

    function _obsBalance() internal view returns (uint256) {
        (bool ok, bytes memory ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("balanceOf(address)", address(this)));
        if (!ok || ret.length < 32) return 0;
        return abi.decode(ret, (uint256));
    }

    // --- Robot setup (admin only, callable immediately after deploy) ---
    function setupRoomieRobotAndLock(address roomieRobotAddress, bytes calldata _pqcPublicKey) external onlyRobotAdmin whenConfigActive {
        require(roomieRobotAddress != address(0), "Robot=0");
        require(_pqcPublicKey.length > 0, "Bad PQC key");
        roomieRobot = roomieRobotAddress;
        roomiePqcKey = _pqcPublicKey;
        daoPqcPublicKey = keccak256(_pqcPublicKey);
        robotConfigured = true;
        emit RoomieRobotSetUp(roomieRobotAddress, keccak256(_pqcPublicKey));
    }

    function updateDaoPqcPublicKey(bytes calldata _newPqcKey) external onlyRobotAdmin whenConfigActive {
        bytes32 old = daoPqcPublicKey;
        roomiePqcKey = _newPqcKey;
        daoPqcPublicKey = keccak256(_newPqcKey);
        emit DaoPqcKeyUpdated(old, keccak256(_newPqcKey));
    }

    function updateRoomiePqcKey(bytes calldata _newPqcKey) external onlyRobotAdmin whenConfigActive {
        bytes32 old = daoPqcPublicKey;
        roomiePqcKey = _newPqcKey;
        daoPqcPublicKey = keccak256(_newPqcKey);
        emit DaoPqcKeyUpdated(old, keccak256(_newPqcKey));
    }

    function updateRobotPqcKey(bytes calldata _newPqcKey) external onlyRobotAdmin whenConfigActive {
        bytes32 old = daoPqcPublicKey;
        roomiePqcKey = _newPqcKey;
        daoPqcPublicKey = keccak256(_newPqcKey);
        emit DaoPqcKeyUpdated(old, keccak256(_newPqcKey));
    }

    function revokeRobotConfigUpdates() external onlyRobotAdmin whenConfigActive {
        require(robotConfigured, "Robot not configured");
        configUpdatesRevoked = true;
        isImmutable = true;
        emit ConfigUpdatesRevoked();
        emit PermissionsRevoked(msg.sender);
    }

    function revokeAndUpdatePermissions() external onlyRobotAdmin whenConfigActive {
        require(robotConfigured, "Robot not configured");
        configUpdatesRevoked = true;
        isImmutable = true;
        emit PermissionsRevoked(msg.sender);
        emit ConfigUpdatesRevoked();
    }
    // --- Membership (no admin) ---
    function joinDAO() external {
        require(!isMember[msg.sender], "Already a member");
        isMember[msg.sender] = true;
        memberStatus[msg.sender] = true;
        memberCount += 1;
        emit MemberJoined(msg.sender, block.timestamp);
        _claimMonthlyLP(msg.sender);
    }

    function claimMonthlyLP() external {
        require(isMember[msg.sender], "Not a member");
        _claimMonthlyLP(msg.sender);
    }

    function _claimMonthlyLP(address member) internal {
        uint256 epoch = getCurrentEpoch();
        require(!monthlyClaimed[member][epoch], "Already claimed this epoch");
        monthlyClaimed[member][epoch] = true;
        monthlyLpBalance[member][epoch] = LP_MONTHLY_AMOUNT;
        emit MonthlyLPIssued(member, epoch, LP_MONTHLY_AMOUNT);
    }

    function getVotingWeight(address member) external view returns (uint256) {
        return monthlyLpBalance[member][getCurrentEpoch()];
    }

    // --- Governance ---
    function createProposal(string calldata description, uint256 durationDays) external returns (uint256) {
        require(isMember[msg.sender], "Not a member");
        require(bytes(description).length > 0, "Empty description");
        require(durationDays > 0 && durationDays <= 30, "Duration 1-30 days");
        uint256 epoch = getCurrentEpoch();
        uint256 bal = monthlyLpBalance[msg.sender][epoch];
        require(bal >= PROPOSAL_COST_LP, "Need 50 LP to propose");
        monthlyLpBalance[msg.sender][epoch] = bal - PROPOSAL_COST_LP;
        uint256 id = proposalCount++;
        proposals[id] = Proposal({
            proposer: msg.sender,
            payee: address(0),
            description: description,
            budgetOBS: 0,
            milestones: 0,
            epoch: epoch,
            deadline: block.timestamp + durationDays * 1 days,
            yesVotes: 0,
            noVotes: 0,
            finalized: false,
            passed: false,
            executed: false
        });
        emit ProposalCreated(id, msg.sender, description, proposals[id].deadline);
        return id;
    }

    /// @notice Funded proposal (robot-executable after passing vote).
    function createFundedProposal(string calldata description, address payee, uint256 budgetOBS, uint8 milestones, uint256 durationDays) external returns (uint256 id) {
        require(isMember[msg.sender], "Not a member");
        require(bytes(description).length > 0, "Empty description");
        require(durationDays > 0 && durationDays <= 30, "Duration 1-30 days");
        require(payee != address(0) && budgetOBS > 0, "Bad payee/budget");
        require(milestones > 0 && milestones <= MAX_MILESTONES, "Bad milestones");
        require(budgetOBS >= milestones, "Bad budget");
        uint256 epoch = getCurrentEpoch();
        uint256 bal = monthlyLpBalance[msg.sender][epoch];
        require(bal >= PROPOSAL_COST_LP, "Need 50 LP to propose");
        monthlyLpBalance[msg.sender][epoch] = bal - PROPOSAL_COST_LP;
        id = proposalCount++;
        proposals[id] = Proposal({
            proposer: msg.sender,
            payee: payee,
            description: description,
            budgetOBS: budgetOBS,
            milestones: milestones,
            epoch: epoch,
            deadline: block.timestamp + durationDays * 1 days,
            yesVotes: 0,
            noVotes: 0,
            finalized: false,
            passed: false,
            executed: false
        });
        emit ProposalCreated(id, msg.sender, description, proposals[id].deadline);
        return id;
    }

    function vote(uint256 proposalId, bool support) external {
        require(isMember[msg.sender], "Not a member");
        Proposal storage p = proposals[proposalId];
        require(p.proposer != address(0), "No proposal");
        require(block.timestamp <= p.deadline, "Voting ended");
        require(!hasVoted[proposalId][msg.sender], "Already voted");
        uint256 weight = monthlyLpBalance[msg.sender][p.epoch];
        require(weight > 0, "No LP weight");
        hasVoted[proposalId][msg.sender] = true;
        if (support) p.yesVotes += weight; else p.noVotes += weight;
        emit VoteCast(proposalId, msg.sender, support, weight);
    }

    function finalizeProposal(uint256 proposalId) external {
        Proposal storage p = proposals[proposalId];
        require(p.proposer != address(0), "No proposal");
        require(block.timestamp > p.deadline, "Voting open");
        require(!p.finalized, "Already finalized");
        p.finalized = true;
        p.passed = p.yesVotes > p.noVotes;
        emit ProposalFinalized(proposalId, p.passed, p.yesVotes, p.noVotes);
    }

    // --- Vault / bonding curve ---
    function depositOBS(uint256 amount) external {
        require(amount > 0, "Amount=0");
        require(IERC20(OBS_TOKEN).transferFrom(msg.sender, address(this), amount), "OBS transfer failed");
        obsVaultBalance += amount;
        emit VaultDeposit(OBS_TOKEN, msg.sender, amount);
    }

    /// @notice Disabled: bonding curve is read from real OBS curve, not fake DAI deposits.
    function depositDAI(uint256, address) external pure {
        revert("Use real OBS bonding curve; fake DAI deposit disabled");
    }
    // --- Hybrid PQC (ECDSA sender + on-chain PQC proof) ---
    function _verifyRobotPqc(bytes32 digest, bytes calldata pqcSignature) internal view returns (bool) {
        bytes32 pkHash = daoPqcPublicKey;
        if (pkHash == bytes32(0)) return false;

        // (a) External verifier staticcall (preferred: stored public key bytes)
        if (roomiePqcKey.length > 0) {
            (bool ok, bytes memory ret) = PQC_VERIFIER.staticcall(
                abi.encodeWithSignature("verify(bytes32,bytes,bytes)", digest, pqcSignature, roomiePqcKey)
            );
            if (ok && ret.length >= 32 && abi.decode(ret, (bool))) return true;
        }
        // (a2) External verifier staticcall (compat: key hash)
        {
            (bool ok, bytes memory ret) = PQC_VERIFIER.staticcall(
                abi.encodeWithSignature("verify(bytes32,bytes,bytes32)", digest, pqcSignature, pkHash)
            );
            if (ok && ret.length >= 32 && abi.decode(ret, (bool))) return true;
        }

        // (b) On-chain native WOTS+ verification fallback (no insecure hash-commitment fallback).
        if (pqcSignature.length == 67 * 32 + 32) {
            (bytes32[67] memory sig, bytes32 seed) = abi.decode(pqcSignature, (bytes32[67], bytes32));
            return ObscuraPQC.verify(digest, sig, seed, pkHash);
        }
        if (pqcSignature.length == 67 * 32) {
            bytes32[67] memory sig = abi.decode(pqcSignature, (bytes32[67]));
            bytes32 seed = keccak256(abi.encode(address(this), block.chainid, roomieRobot));
            return ObscuraPQC.verify(digest, sig, seed, pkHash);
        }
        return false;
    }

    function _robotGate(bytes32 digest, uint256 nonce, bytes calldata pqcSignature) internal {
        require(msg.sender == roomieRobot, "Only robot");
        require(roomieRobot != address(0), "Robot not set");
        require(nonce == robotNonce, "Bad nonce");
        require(_verifyRobotPqc(digest, pqcSignature), "PQC verification failed");
        unchecked { ++robotNonce; }
    }

    // --- Robot-gated project execution (tied to proposals/votes/milestones) ---
    function robotActivateProject(uint256 proposalId, uint256 nonce, bytes calldata pqcSignature) external returns (uint256 projectId) {
        bytes32 digest = keccak256(abi.encode(address(this), block.chainid, "ACTIVATE", proposalId, nonce, daoPqcPublicKey));
        _robotGate(digest, nonce, pqcSignature);
        Proposal storage p = proposals[proposalId];
        require(p.proposer != address(0), "No proposal");
        require(p.finalized && p.passed, "Not passed");
        require(p.budgetOBS > 0 && p.payee != address(0), "Not funded proposal");
        require(!proposalActivated[proposalId], "Already activated");
        proposalActivated[proposalId] = true;
        p.executed = true;
        projectId = ++projectCount;
        projects[projectId] = Project({
            proposalId: proposalId,
            payee: p.payee,
            budgetOBS: p.budgetOBS,
            released: 0,
            milestones: p.milestones,
            milestonesDone: 0,
            lastTrancheAt: 0,
            completed: false
        });
        emit ProjectActivated(projectId, proposalId, p.payee, p.budgetOBS, p.milestones);
    }

    /// @notice Robot bimonthly milestone spend (spec name). Project-tracked, 60-day interval, 5B unlock.
    function authorizeBimonthlySpend(uint256 projectId, uint256 amount, string calldata milestone, uint256 nonce, bytes calldata pqcSignature) external {
        bytes32 digest = keccak256(abi.encode(address(this), block.chainid, "SPEND", projectId, amount, keccak256(bytes(milestone)), nonce, daoPqcPublicKey));
        _robotGate(digest, nonce, pqcSignature);
        _executeMilestone(projectId, amount, milestone);
    }

    /// @notice Legacy signature disabled to prevent untracked drains.
    function authorizeBimonthlySpend(address, uint256, string calldata, uint256, bytes calldata) external pure {
        revert("Use authorizeBimonthlySpend(projectId,amount,milestone,nonce,pqcSignature)");
    }

    function _executeMilestone(uint256 projectId, uint256 amount, string memory milestone) internal {
        require(fundsUnlocked(), "Bonding curve not unlocked (5B DAI)");
        Project storage pr = projects[projectId];
        require(pr.payee != address(0), "No project");
        require(!pr.completed, "Project done");
        require(bytes(milestone).length > 0, "Milestone required");
        require(amount > 0, "Amount=0");

        require(block.timestamp >= lastAuthorizationTime + BIMONTHLY_INTERVAL, "Auth too soon (60 days)");
        require(block.timestamp >= uint256(pr.lastTrancheAt) + MIN_TRANCHE_INTERVAL, "Tranche too soon (60 days)");

        uint8 next = pr.milestonesDone + 1;
        require(next <= pr.milestones, "No milestones left");
        uint256 tranche = next == pr.milestones ? (pr.budgetOBS - pr.released) : (pr.budgetOBS / pr.milestones);
        require(amount == tranche, "Amount must equal tranche");
        require(pr.released + amount <= pr.budgetOBS, "Exceeds budget");

        uint256 vaultBal = _obsBalance();
        uint256 maxSpend = (vaultBal * MAX_BIMONTHLY_BPS) / 10000;
        require(amount <= maxSpend, "Exceeds 10% cap");
        require(amount <= vaultBal, "Insufficient vault");

        pr.milestonesDone = next;
        pr.released += amount;
        pr.lastTrancheAt = uint64(block.timestamp);
        pr.completed = next >= pr.milestones;
        lastAuthorizationTime = block.timestamp;
        periodStart = block.timestamp;
        periodSpent = amount;
        if (obsVaultBalance >= amount) { obsVaultBalance -= amount; } else { obsVaultBalance = 0; }

        require(IERC20(OBS_TOKEN).transfer(pr.payee, amount), "OBS transfer failed");
        emit MilestoneReleased(projectId, next, amount, milestone);
        emit RobotSpendAuthorized(msg.sender, pr.payee, amount, milestone, block.timestamp);
        if (pr.completed) emit ProjectCompleted(projectId, pr.released);
    }

    function members(address account) external view returns (bool) { return isMember[account]; }
}
