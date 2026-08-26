import { expect } from "chai";
import pkg from "hardhat";
const { ethers } = pkg;

describe("VerticalGrowIndiaIskonDAO - Final Production Architecture Test Suite", function () {
  let dao, owner, attacker;
  const EXPECTED_OBS_TOKEN = "0x2D8760e2877148d239a54952A458710553B2B54b";
  const EXPECTED_MASTER_WALLET = "0xaF570ce3b32D765b1236635B0f541a7487A1fB8e";

  beforeEach(async function () {
    [owner, attacker] = await ethers.getSigners();

    const DAOFactory = await ethers.getContractFactory("VerticalGrowIndiaIskonDAO");
    dao = await DAOFactory.deploy(EXPECTED_OBS_TOKEN, "0x1234567890abcdef");
    await dao.waitForDeployment();
  });

  describe("1. Hardcoded Security & Constants", function () {
    it("Should hardcode the exact OBS token address and master controller wallet", async function () {
      expect(await dao.OBS_TOKEN_ADDRESS()).to.equal(EXPECTED_OBS_TOKEN);
      expect(await dao.MASTER_CONTROLLER_WALLET()).to.equal(EXPECTED_MASTER_WALLET);
    });

    it("Should protect setupRoomieRobotAndLock against unauthorized callers", async function () {
      // Using an even number of hex digits ("0x1234") for valid bytes encoding
      await expect(
        dao.connect(attacker).setupRoomieRobotAndLock(attacker.address, "0x1234")
      ).to.be.revertedWith("Unauthorized: Master Controller only");
    });
  });
});
