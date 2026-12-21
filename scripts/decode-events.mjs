/**
 * Topic-layout decoder for the DAO governance events.
 *
 * An event's `indexed` flags are NOT part of its topic0 hash, so two signatures that are shared
 * between this contract and the corral events cannot be told apart by topic0 alone. An indexer
 * that resolves the ABI with different indexed flags will read topics as data (or vice versa) and
 * mis-decode the log. This decoder fixes the layout by topic position instead — the same
 * topic-layout decode used by the corral backend.
 *
 * Event layouts (see contracts/VerticalGrowIndiaIskonDAO.sol):
 *   ProposalCreated topic0 = 0x6b04e3d1...
 *     topics[1] = proposalId (uint256), topics[2] = proposer (address)
 *     data      = abi.encode(description (string), budget, deadline, costPaid (uint256s))
 *   Voted          topic0 = 0x7c2de587...
 *     topics[1] = proposalId (uint256), topics[2] = voter (address)
 *     data      = abi.encode(support (bool), weight (uint256))
 *
 * Usage:
 *   RPC_URL=https://arb1.arbitrum.io/rpc node scripts/decode-events.mjs <txHash> [daoAddress]
 *   node scripts/decode-events.mjs --self-test
 */
import { ethers } from "ethers";

const PROPOSAL_CREATED_TOPIC0 =
  "0x6b04e3d11c426737470e9f5cdd847185e72cb1b770b7b6781c49838732a9011e";
const VOTED_TOPIC0 =
  "0x7c2de587c00d75474a0c6c6fa96fd3b45dc974cd4e8a75f712bb84c950dce1b5";

const coder = ethers.AbiCoder.defaultAbiCoder();

/** Decode one RPC log using the fixed topic layout. Returns null for unrelated events. */
export function decodeLogByTopicLayout(log) {
  if (!log || !Array.isArray(log.topics) || log.topics.length === 0) return null;
  const [topic0, ...topics] = log.topics;

  if (topic0 === PROPOSAL_CREATED_TOPIC0) {
    if (topics.length !== 2) throw new Error("ProposalCreated: expected 2 indexed topics");
    const proposalId = coder.decode(["uint256"], topics[0])[0];
    const proposer = ethers.getAddress("0x" + topics[1].slice(-40));
    const [description, budget, deadline, costPaid] = coder.decode(
      ["string", "uint256", "uint256", "uint256"],
      log.data,
    );
    return {
      event: "ProposalCreated",
      proposalId,
      proposer,
      description,
      budget,
      deadline,
      costPaid,
      log,
    };
  }

  if (topic0 === VOTED_TOPIC0) {
    if (topics.length !== 2) throw new Error("Voted: expected 2 indexed topics");
    const proposalId = coder.decode(["uint256"], topics[0])[0];
    const voter = ethers.getAddress("0x" + topics[1].slice(-40));
    const [support, weight] = coder.decode(["bool", "uint256"], log.data);
    return { event: "Voted", proposalId, voter, support, weight, log };
  }

  return null;
}

/** Decode all recognized governance events from a transaction receipt. */
export function decodeReceipt(receipt, daoAddress) {
  const wanted = daoAddress ? ethers.getAddress(daoAddress).toLowerCase() : null;
  return receipt.logs
    .filter((log) => !wanted || log.address.toLowerCase() === wanted)
    .map(decodeLogByTopicLayout)
    .filter(Boolean);
}

function bigintReplacer(_key, value) {
  return typeof value === "bigint" ? value.toString() : value;
}

function selfTest() {
  const iface = new ethers.Interface([
    "event ProposalCreated(uint256 indexed proposalId, address indexed proposer, string description, uint256 budget, uint256 deadline, uint256 costPaid)",
    "event Voted(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight)",
  ]);

  if (iface.getEvent("ProposalCreated").topicHash !== PROPOSAL_CREATED_TOPIC0) {
    throw new Error("ProposalCreated topic0 constant is stale");
  }
  if (iface.getEvent("Voted").topicHash !== VOTED_TOPIC0) throw new Error("Voted topic0 constant is stale");

  const proposer = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";
  const proposalLog = iface.encodeEventLog(iface.getEvent("ProposalCreated"), [
    7n, proposer, "OFFGRID ISKON vertical grow", 500n, 1000n, 50n,
  ]);
  const proposal = decodeLogByTopicLayout({ topics: proposalLog.topics, data: proposalLog.data });
  if (
    proposal.event !== "ProposalCreated" ||
    proposal.proposalId !== 7n ||
    proposal.proposer !== proposer ||
    proposal.description !== "OFFGRID ISKON vertical grow" ||
    proposal.budget !== 500n ||
    proposal.deadline !== 1000n ||
    proposal.costPaid !== 50n
  ) throw new Error("ProposalCreated topic-layout decode failed");

  const voteLog = iface.encodeEventLog(iface.getEvent("Voted"), [7n, proposer, true, 100n]);
  const vote = decodeLogByTopicLayout({ topics: voteLog.topics, data: voteLog.data });
  if (
    vote.event !== "Voted" ||
    vote.proposalId !== 7n ||
    vote.voter !== proposer ||
    vote.support !== true ||
    vote.weight !== 100n
  ) throw new Error("Voted topic-layout decode failed");

  if (decodeLogByTopicLayout({ topics: [ethers.ZeroHash], data: "0x" }) !== null) {
    throw new Error("unrelated event must be ignored");
  }
  console.log("OK: ProposalCreated / Voted topic-layout decode (self-test)");
}

async function main() {
  const [, , txHashOrFlag, daoAddress] = process.argv;
  if (txHashOrFlag === "--self-test") return selfTest();
  if (!txHashOrFlag || !/^0x[0-9a-fA-F]{64}$/.test(txHashOrFlag)) {
    console.error("Usage: node scripts/decode-events.mjs <txHash> [daoAddress]  |  --self-test");
    process.exitCode = 1;
    return;
  }
  const provider = new ethers.JsonRpcProvider(
    process.env.RPC_URL || "https://arb1.arbitrum.io/rpc",
  );
  const receipt = await provider.getTransactionReceipt(txHashOrFlag);
  if (!receipt) throw new Error("Transaction receipt not found (not mined on this RPC?)");
  console.log(JSON.stringify(decodeReceipt(receipt, daoAddress), bigintReplacer, 2));
}

main().catch((err) => {
  console.error(err.message);
  process.exitCode = 1;
});
