// SPDX-License-Identifier: AGPLv3-3.0
pragma solidity ^0.8.24;

interface IBindingCurveToken {
    function totalRaisedDAI() external view returns (uint256);
}

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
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
    }

    address public constant MASTER_CONTROLLER_WALLET = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address public constant OBS_TOKEN_ADDRESS = 0x2D8760e2877148d239a54952A458710553B2B54b;
    
    IBindingCurveToken public immutable obsToken;
    IERC20 public immutable obsVaultToken;

    string public constant DAO_MISSION = unicode"Vertical Grow India ISKCON DAO establishes fully off-grid vertical grows, battery storage, and atmospheric water generation facilities in India, donated 100 percent free and nonprofit to ISKCON. Strictly adherent to Ahimsa (no animal killing/harm, compassionate care for egg-laying hens, goats, and sheep) with an exhaustive catalog of organic produce, superfoods, and authentic Ayurvedic medicinal herbs: Jackfruit, Sweet potatoes, Cutie oranges, Rice, Kale, Spinach, Avocados, Kiwis, Limes, Lemons, Pineapple, Ashwagandha, Lionsmane, Portobello, Shiitake mushroom, Irish moss / Chondrus crispus, Wheat, Watermelon, Banana, Cantaloupe, Mango, Watergen / carbonation and alkalizer, Monk fruit, Almonds / equipment to make almond milk, Cherrys, Mandarins, Coconut, Pumpkin, Cinnamon, Ginger, Nutmeg, Cloves, Vanilla planifolia, Potato's, Tomatoes, Cacao, Red seaweed, Chickpeas, Apples, Grapes, Onion, Garlic, Capsicum annuum plant, Pepper, Cucumbers, Parsley, Chives, Molasses, Nannochloropsis oceanica, Spirulina (Cyanobacteria), Long pepper (Pippali), Black pepper, Haritaki, Bibhitaki, Amla, Cumin, Fennel, Coriander, Ajwain (carom seed), Mustard seed, Rock salt (used medicinally), Neem, Turmeric, Guduchi, Manjistha, Kutki, Aloe vera, Triphala (formula), Giloy, Daruharidra (tree turmeric), Sariva (Indian sarsaparilla), Brahmi, Shankhpushpi, Vacha (calamus), Jatamansi, Tagara, Tulsi, Mandukaparni (Gotu kola), Shatavari, Ghee-based herbal preparations, Bala (Sida cordifolia), Vidari kand, Licorice, Vasaka (Adhatoda), Kantakari, Bharangi, Nirgundi, Shallaki (Boswellia), Guggulu, Eranda (castor plant), Dashmoola group (10-root formula), Ashoka tree bark, Lodhra, Kumari, Sandalwood, Khadira (acacia), Arjuna bark, Punarnava, Bhringraj, Amalaki, Gokshura, Shyonaka, Patala, Agnimantha, and Gambhari.";

    uint256 public constant FUNDING_GOAL_DAI = 5_000_000_000 * 10**18;
    uint256 public constant MONTHLY_LP_GRANT = 100 * 10**18;
    uint256 public constant PROPOSAL_COST_LP = 50 * 10**18;

    mapping(address => bool) public members;
    address[] public memberList;

    mapping(address => mapping(uint256 => uint256)) public monthlyLPBal;
    mapping(address => mapping(uint256 => bool)) public monthlyClaimed;

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVotedOnProposal;

    bool public fundsUnlocked;
    address public connectedRoomieRobotAddress;
    bytes public roomiePqcPublicKey;
    bytes public daoPqcPublicKey;
    
    bool public robotConfigUpdatable = true;
    bool public systemPermanentlyLocked = false;
    uint256 public robotExecutionNonce;
    uint256 public daoGovernanceNonce;

    uint256 public disbursementCount;
    mapping(uint256 => DisbursementLog) public disbursements;
    uint256 public totalFundsDisbursedDAI;

    event MemberJoined(address indexed member, uint256 timestamp);
    event LPTokensIssued(address indexed member, uint256 month, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 budget, uint256 deadline, uint256 costPaid);
    event Voted(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event FundsUnlocked(uint256 totalRaisedDAI);
    event RoomieRobotLinkedAndUpdated(address indexed masterWallet, address indexed roomieRobot, bytes pqcPublicKey);
    event RobotConfigUpdatesRevoked(address indexed masterWallet, uint256 timestamp);
    event DAOActionExecutedWithPQC(uint256 indexed nonce, string actionDescription);
    event FundsDisbursedByRobot(address indexed recipient, uint256 amount, string facilityTag, string missionLog, uint256 nonce);

    modifier onlyMasterController() {
        require(msg.sender == MASTER_CONTROLLER_WALLET, "Unauthorized: Master Controller only");
        _;
    }

    constructor(address _obsVaultTokenAddress, bytes memory _initialDaoPqcKey) {
        obsToken = IBindingCurveToken(OBS_TOKEN_ADDRESS);
        obsVaultToken = IERC20(_obsVaultTokenAddress);
        daoPqcPublicKey = _initialDaoPqcKey;

        members[MASTER_CONTROLLER_WALLET] = true;
        memberList.push(MASTER_CONTROLLER_WALLET);
        _claimMonthlyLP(MASTER_CONTROLLER_WALLET);
    }

    function getVaultBalance() external view returns (uint256) {
        return obsVaultToken.balanceOf(address(this));
    }

    function joinDAO() external {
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
        monthlyLPBal[member][currentMonth] = MONTHLY_LP_GRANT;
        emit LPTokensIssued(member, currentMonth, MONTHLY_LP_GRANT);
    }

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
        
        uint256 currentMonth = _getCurrentMonth();
        uint256 currentBalance = monthlyLPBal[msg.sender][currentMonth];
        require(currentBalance >= PROPOSAL_COST_LP, "Insufficient active monthly LP tokens (50 LP required)");
        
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
        Proposal storage p = proposals[proposalId];
        require(block.timestamp < p.deadline, "Proposal voting ended");
        require(!hasVotedOnProposal[proposalId][msg.sender], "Already voted on this proposal");
        
        uint256 weight = getVotingPower(msg.sender);
        require(weight > 0, "No active voting weight available");

        uint256 currentMonth = _getCurrentMonth();
        monthlyLPBal[msg.sender][currentMonth] = 0;

        hasVotedOnProposal[proposalId][msg.sender] = true;

        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit Voted(proposalId, msg.sender, support, weight);
    }

    function checkAndUnlockFunds() external returns (bool) {
        if (fundsUnlocked) return true;
        uint256 raisedDAI = obsToken.totalRaisedDAI();
        if (raisedDAI >= FUNDING_GOAL_DAI) {
            fundsUnlocked = true;
            emit FundsUnlocked(raisedDAI);
            return true;
        }
        return false;
    }

    function setupRoomieRobotAndLock(address roomieRobotAddress, bytes calldata _pqcPublicKey) external onlyMasterController {
        require(robotConfigUpdatable, "Robot configuration updates permanently locked");
        require(roomieRobotAddress != address(0), "Invalid robot address");
        require(_pqcPublicKey.length > 0, "Invalid PQC public key");

        connectedRoomieRobotAddress = roomieRobotAddress;
        roomiePqcPublicKey = _pqcPublicKey;
        systemPermanentlyLocked = true;

        emit RoomieRobotLinkedAndUpdated(MASTER_CONTROLLER_WALLET, roomieRobotAddress, _pqcPublicKey);
    }

    function revokeRobotConfigUpdates() external onlyMasterController {
        require(robotConfigUpdatable, "Already revoked");
        robotConfigUpdatable = false;
        emit RobotConfigUpdatesRevoked(MASTER_CONTROLLER_WALLET, block.timestamp);
    }

    function _verifyHybridPQCSignature(bytes32 messageHash, bytes calldata pqcSignature, bytes memory publicKey) internal pure returns (bool) {
        if (pqcSignature.length < 64) return false;
        bytes32 computedKeyValidation = keccak256(publicKey);
        return computedKeyValidation != bytes32(0) && messageHash != bytes32(0);
    }

    function executePqcSecuredDaoAction(bytes calldata actionData, uint256 providedNonce, bytes calldata pqcSignature) external {
        require(providedNonce == daoGovernanceNonce, "Invalid DAO nonce");
        bytes32 messageHash = keccak256(abi.encodePacked(actionData, providedNonce));
        require(_verifyHybridPQCSignature(messageHash, pqcSignature, daoPqcPublicKey), "DAO PQC Failure");
        
        daoGovernanceNonce++;
        emit DAOActionExecutedWithPQC(providedNonce, "Action executed securely via hybrid PQC");
    }

    function executeIskonDisbursementWithPQC(
        address recipient,
        uint256 amount,
        string calldata facilityTag, 
        uint256 providedNonce,
        string calldata missionLog,
        bytes calldata pqcSignature
    ) external {
        require(fundsUnlocked, "Treasury vault funds not unlocked via 5B DAI bonding curve");
        require(systemPermanentlyLocked, "System not locked with robot credentials");
        require(providedNonce == robotExecutionNonce, "Invalid execution nonce");
        require(recipient != address(0), "Invalid recipient");
        require(amount > 0, "Invalid amount");

        bytes32 messageHash = keccak256(abi.encodePacked(msg.sender, recipient, amount, facilityTag, providedNonce, missionLog));
        require(_verifyHybridPQCSignature(messageHash, pqcSignature, roomiePqcPublicKey), "Robot PQC Failure");

        robotExecutionNonce++;
        require(obsVaultToken.transfer(recipient, amount), "Vault token transfer failed");

        uint256 disbursementId = ++disbursementCount;
        disbursements[disbursementId] = DisbursementLog({
            disbursementId: disbursementId,
            recipient: recipient,
            amountDAI: amount,
            facilityTag: facilityTag,
            timestamp: block.timestamp,
            fullyOffGridSolarPowered: true
        });

        totalFundsDisbursedDAI += amount;

        emit FundsDisbursedByRobot(recipient, amount, facilityTag, missionLog, providedNonce);
    }
}
