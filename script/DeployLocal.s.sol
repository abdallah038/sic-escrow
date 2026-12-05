// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {SICEscrow} from "../src/SICEscrow.sol";

/// @notice Deploys MockUSDC and SICEscrow on local Anvil and mints test USDC to the poster.
/// @dev Refuses every chain except Anvil (31337, 1337). The deployer key is PRIVATE_KEY in the environment.
///      Anvil addresses below are the public default accounts. They are not secret and hold no value.
contract DeployLocal is Script {
    /// @dev Anvil account #1. Receives the protocol fee.
    address internal constant TREASURY = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    /// @dev Anvil account #2. Immutable dispute arbiter.
    address internal constant ARBITER = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;
    /// @dev Anvil account #3. Poster funded with mock USDC.
    address internal constant POSTER = 0x90F79bf6EB2c4f870365E785982E1f101E93b906;

    uint256 internal constant POSTER_MINT = 10_000 * 1e6;

    function run() external {
        if (block.chainid != 31337 && block.chainid != 1337) {
            revert("DeployLocal: local anvil only (chain id 31337 or 1337)");
        }

        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        uint256 taskCap = vm.envOr("MAX_TASK_AMOUNT", uint256(100e6));
        uint256 tvlCap = vm.envOr("MAX_TOTAL_ESCROWED", uint256(1_000e6));
        if (taskCap == 0 || taskCap > 100e6) {
            revert("DeployLocal: MAX_TASK_AMOUNT exceeds the hard ceiling");
        }
        if (tvlCap == 0 || tvlCap > 1_000e6) {
            revert("DeployLocal: MAX_TOTAL_ESCROWED exceeds the hard ceiling");
        }
        if (taskCap > tvlCap) revert("DeployLocal: MAX_TASK_AMOUNT exceeds MAX_TOTAL_ESCROWED");

        vm.startBroadcast(deployerKey);

        MockUSDC usdc = new MockUSDC();
        SICEscrow escrow = new SICEscrow(address(usdc), TREASURY, ARBITER, 50, uint64(3 days), false);
        escrow.setMaxTaskAmount(taskCap);
        escrow.setMaxTotalEscrowed(tvlCap);
        usdc.mint(POSTER, POSTER_MINT);

        vm.stopBroadcast();

        console2.log("USDC", address(usdc));
        console2.log("ESCROW", address(escrow));
        console2.log("FEE_RECIPIENT", TREASURY);
        console2.log("ARBITER", ARBITER);
        console2.log("POSTER", POSTER);
        console2.log("POSTER_MINT", POSTER_MINT);
        console2.log("MAX_TASK_AMOUNT", taskCap);
        console2.log("MAX_TOTAL_ESCROWED", tvlCap);
    }
}
