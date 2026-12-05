// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {SICEscrow} from "../src/SICEscrow.sol";

/// @notice Deploys SICEscrow on Base Sepolia by default, or on Base mainnet when SIC_MAINNET=true.
/// @dev Does not deploy MockUSDC. Does not read or log PRIVATE_KEY beyond signing the broadcast.
///      Testnet path (SIC_MAINNET unset or false): chain id 84532, and the Base mainnet USDC address is rejected.
///      Mainnet path (SIC_MAINNET=true): chain id 8453, and USDC_ADDRESS must be Circle's Base mainnet USDC.
///      The fee cap, fee recipient rules, and pause behavior are unchanged.
contract DeployBaseSepolia is Script {
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant BASE_MAINNET = 8453;
    address internal constant BASE_MAINNET_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    function run() external {
        bool mainnet = vm.envOr("SIC_MAINNET", false);
        address usdc = vm.envAddress("USDC_ADDRESS");

        if (mainnet) {
            if (block.chainid != BASE_MAINNET) {
                revert("DeployBaseSepolia: SIC_MAINNET=true requires Base mainnet chain id 8453");
            }
            if (usdc != BASE_MAINNET_USDC) {
                revert("DeployBaseSepolia: mainnet USDC_ADDRESS must be Circle Base USDC");
            }
        } else {
            if (block.chainid != BASE_SEPOLIA) {
                revert(
                    "DeployBaseSepolia: testnet path requires Base Sepolia (84532). Set SIC_MAINNET=true for Base mainnet"
                );
            }
            if (usdc == BASE_MAINNET_USDC) {
                revert("DeployBaseSepolia: refusing Base mainnet USDC on the testnet path");
            }
        }

        address treasury = vm.envAddress("FEE_RECIPIENT");
        address arbiter = vm.envAddress("ARBITER");

        uint256 feeRaw = vm.envOr("FEE_BPS", uint256(50));
        if (feeRaw > type(uint16).max) revert("DeployBaseSepolia: FEE_BPS does not fit in uint16");
        uint16 feeBps = uint16(feeRaw);

        uint256 reviewRaw = vm.envOr("REVIEW_WINDOW", uint256(3 days));
        if (reviewRaw > type(uint64).max) revert("DeployBaseSepolia: REVIEW_WINDOW does not fit in uint64");
        uint64 reviewWindow = uint64(reviewRaw);

        uint256 deployerKey = vm.envUint("PRIVATE_KEY");

        uint256 taskCap = vm.envOr("MAX_TASK_AMOUNT", uint256(100e6));
        uint256 tvlCap = vm.envOr("MAX_TOTAL_ESCROWED", uint256(1_000e6));
        if (taskCap == 0 || taskCap > 100e6) {
            revert("DeployBaseSepolia: MAX_TASK_AMOUNT exceeds the hard ceiling");
        }
        if (tvlCap == 0 || tvlCap > 1_000e6) {
            revert("DeployBaseSepolia: MAX_TOTAL_ESCROWED exceeds the hard ceiling");
        }
        if (taskCap > tvlCap) revert("DeployBaseSepolia: MAX_TASK_AMOUNT exceeds MAX_TOTAL_ESCROWED");

        vm.startBroadcast(deployerKey);
        SICEscrow escrow = new SICEscrow(usdc, treasury, arbiter, feeBps, reviewWindow, mainnet);
        escrow.setMaxTaskAmount(taskCap);
        escrow.setMaxTotalEscrowed(tvlCap);
        vm.stopBroadcast();

        console2.log("ESCROW", address(escrow));
        console2.log("USDC", usdc);
        console2.log("CHAIN_ID", block.chainid);
        console2.log("MAINNET_ENABLED", mainnet ? uint256(1) : uint256(0));
        console2.log("FEE_BPS", uint256(feeBps));
        console2.log("REVIEW_WINDOW", uint256(reviewWindow));
        console2.log("MAX_TASK_AMOUNT", taskCap);
        console2.log("MAX_TOTAL_ESCROWED", tvlCap);
        console2.log("NOT_AUDITED", uint256(1));
    }
}
